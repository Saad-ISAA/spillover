// Follows the focused workspace and keeps one state for the panel, the status bar item and the
// commands. Every reading is kept under the computer it was asked from, and only the computer on
// screen is shown. An answer that a newer focus, setting or check has overtaken is dropped.
import { listWorkspaces, runCheck, type CheckSettings, type Clock, type Host } from './check.ts'
import { decide, focusOf, sameFocus, type Focus } from './follow.ts'
import type { PanelState, Problem, Reading } from './protocol.ts'
import { CheckFailed } from './reading.ts'

export type MonitorSettings = CheckSettings & { ssh: string; minutes: number }
export type MonitorDeps = {
  host: Host
  settings(): Promise<MonitorSettings>
  /** `later` runs something once after a wait and returns how to cancel it. */
  clock: Clock & { later(ms: number, run: () => void): () => void }
  changed(state: PanelState): void
  log(line: string): void
}
type Context = { workspaceId?: string } | null
type Kept = { reading: Reading | null; goodAt: number | null }
type Check = { key: string; abort: AbortController; done: Promise<void> }

const SETTINGS_PAUSE_MS = 500
const MINUTE = 60_000
const BROKEN: Problem = { code: 'unreadable', title: "The check didn't finish", detail: 'Something went wrong in the plugin. See its log in Orca, then refresh.' }

export function createMonitor({ host, settings, clock, changed, log }: MonitorDeps) {
  const state: PanelState = { rev: 0, checking: true, computer: null, reading: null, problem: null, lastGoodAt: null }
  /** By computer: '' is this one, anything else is the SSH destination. */
  const kept = new Map<string, Kept>()
  let shownKey: string | null = null
  let minutes = 5
  let focus: Focus = { kind: 'unread' }
  /** Counts what Orca said about the focus, so an older answer never replaces a newer one. */
  let focusTurn = 0
  /** The newest decision under way; older ones stop when they see a higher number. */
  let turn = 0
  let deciding: Promise<void> | null = null
  let check: Check | null = null
  /** Every check that still has a terminal open, overtaken ones included. */
  const open = new Set<Promise<void>>()
  let cancelTimer = () => {}
  let stopped = false

  const show = () => {
    if (stopped) return
    // Grows across restarts of the plugin too, so the panel can drop what arrives late.
    state.rev = Math.max(state.rev + 1, clock.now())
    changed({ ...state })
  }
  /** Takes the numbers and the name down together, until the next decision. */
  const clear = () => {
    shownKey = null
    Object.assign(state, { checking: true, computer: null, reading: null, problem: null, lastGoodAt: null })
  }
  const schedule = (ms: number, run: () => void) => {
    cancelTimer()
    if (!stopped) cancelTimer = clock.later(ms, run)
  }
  const recheck = () => schedule(minutes * MINUTE, () => void refresh())
  const run = (work: Promise<void>) => {
    const mine: Promise<void> = work.finally(() => {
      if (deciding === mine) deciding = null
    })
    deciding = mine
  }

  const follow = async (mine: number, force: boolean) => {
    const overtaken = () => stopped || mine !== turn
    cancelTimer()
    let now: MonitorSettings
    try {
      now = await settings()
    } catch (error) {
      if (overtaken()) return
      log(`settings failed: ${String(error)}`)
      clear()
      Object.assign(state, { checking: false, problem: BROKEN })
      recheck()
      return show()
    }
    if (overtaken()) return
    const listed = await listWorkspaces(host).catch((error: unknown) => {
      log(`workspace list failed: ${String(error)}`)
      return null
    })
    if (overtaken()) return
    minutes = now.minutes
    const { ssh, ...computer } = decide(focus, listed, now.ssh)
    const key = ssh ?? ''
    const last = kept.get(key)
    if (shownKey !== key) {
      shownKey = key
      Object.assign(state, { reading: last?.reading ?? null, lastGoodAt: last?.goodAt ?? null, problem: null })
    }
    state.computer = computer
    if (check && check.key !== key) {
      check.abort.abort()
      check = null
    }
    const age = last?.reading && last.goodAt !== null ? clock.now() - last.goodAt : Infinity
    // Below zero after the computer's clock was set back.
    const fresh = age >= 0 && age < minutes * MINUTE
    if (!check && (force || !fresh)) {
      const abort = new AbortController()
      const me: Check = { key, abort, done: Promise.resolve() }
      check = me
      me.done = runCheck(host, now, { ssh, name: computer.name }, listed, clock, abort.signal).then(
        (reading) => finish(me, reading, null, false),
        (error: unknown) => {
          if (check === me) log(`check failed: ${error instanceof CheckFailed ? error.problem.code : String(error)}`)
          finish(me, null, error instanceof CheckFailed ? error.problem : BROKEN, listed === null)
        }
      )
      open.add(me.done)
      void me.done.finally(() => open.delete(me.done))
    }
    state.checking = check !== null
    if (!check) schedule(minutes * MINUTE - age, () => void refresh())
    show()
  }

  function finish(me: Check, reading: Reading | null, problem: Problem | null, soon: boolean) {
    // Overtaken: the person looks at another computer now, or the settings changed.
    if (stopped || check !== me) return
    check = null
    const goodAt = reading ? clock.now() : (kept.get(me.key)?.goodAt ?? null)
    kept.set(me.key, { reading, goodAt })
    // While the focus moves nothing is shown; the decision under way picks this up.
    if (shownKey !== me.key) return
    Object.assign(state, { checking: deciding !== null, reading, problem, lastGoodAt: goodAt })
    if (soon) schedule(MINUTE, () => void refresh())
    else recheck()
    show()
  }

  const moveTo = (next: Focus): boolean => {
    if (sameFocus(focus, next)) return false
    focus = next
    clear()
    show()
    return true
  }

  /** Reads the focus and the numbers again. Waits until what is on screen has settled. */
  async function refresh(): Promise<void> {
    if (stopped) return
    const mine = ++turn
    const asked = focusTurn
    cancelTimer()
    state.checking = true
    show()
    run(
      (async () => {
        const context = await host.call('workspace.readContext').then(
          (answer) => ({ answer: answer as Context }),
          (error: unknown) => void log(`focus failed: ${String(error)}`)
        )
        if (stopped || mine !== turn) return
        // Orca may have announced a newer focus while this was asked.
        if (focusTurn === asked) moveTo(context ? focusOf(context.answer) : { kind: 'unread' })
        await follow(mine, true)
      })()
    )
    while (deciding || check) await (deciding ?? check!.done)
  }

  return {
    state: (): PanelState => ({ ...state }),
    refresh,
    /** For `workspace.changed`, which also comes when a terminal opens: then the focus is the same. */
    focusMoved(context: Context) {
      focusTurn += 1
      if (!stopped && moveTo(focusOf(context))) run(follow(++turn, false))
    },
    settingsChanged() {
      if (stopped) return
      turn += 1
      check?.abort.abort()
      check = null
      kept.clear()
      clear()
      show()
      // A person may still be typing.
      schedule(SETTINGS_PAUSE_MS, () => void refresh())
    },
    /** Waits for running checks, so their terminals are closed. */
    async stop() {
      stopped = true
      cancelTimer()
      check?.abort.abort()
      check = null
      await Promise.all(open)
    }
  }
}
