// Runs in the Orca desktop app: checks on a timer, keeps the status bar item and the panel current.
import { execFile } from 'node:child_process'
import type { OrcaWorkerApi } from 'orca/worker'
import { listWorkspaces, runCheck, workspaceChoices, type CheckSettings } from './check.ts'
import type { PanelState } from './protocol.ts'
import { CheckFailed } from './reading.ts'
import { statusItem } from './view.ts'

const PANEL = 'insights'
const SETTINGS_PAUSE_MS = 500
/** Opens the panel as a person would from a terminal: plugins have no call for it. The command is
 *  `orca` on a Mac and `orca-ide` on Linux. A folder install's key is `local.spillover`. */
const IS_MAC = process.platform === 'darwin'
const OPEN_PANEL = `exec ${IS_MAC ? 'orca' : 'orca-ide'} plugin open local.spillover --panel ${PANEL}`

let stop: (() => Promise<void>) | undefined

export default function activate(orca: OrcaWorkerApi): void {
  const state: PanelState = { checking: false, reading: null, problem: null, source: null, lastGoodAt: null }
  const stopped = new AbortController()
  let running: Promise<void> | undefined
  let timer: ReturnType<typeof setTimeout> | undefined
  let checkAgain = false

  const settings = async (): Promise<CheckSettings & { minutes: number }> => {
    const all = await orca.settings.get()
    const text = (key: string) => String(all[key] ?? '')
    const minutes = typeof all.refreshMinutes === 'number' ? all.refreshMinutes : 5
    return {
      workspace: text('workspace'),
      host: text('host'),
      spilloverPath: text('spilloverPath'),
      ssh: text('ssh'),
      minutes: Math.min(120, Math.max(1, minutes))
    }
  }

  const show = () => {
    orca.panels.post('state', { ...state })
    orca.host.call('statusBar.update', { id: 'limit', ...statusItem(state, Date.now()) }).catch(() => undefined)
  }

  const schedule = (ms: number) => {
    clearTimeout(timer)
    if (!stopped.signal.aborted) timer = setTimeout(() => void refresh(), ms)
  }

  const check = async () => {
    state.checking = true
    show()
    let minutes = 5
    try {
      const now = await settings()
      minutes = now.minutes
      const clock = { now: Date.now, sleep: (ms: number) => new Promise<void>((done) => setTimeout(done, ms)) }
      const { reading, source } = await runCheck(orca.host, now, clock, stopped.signal)
      Object.assign(state, { reading, source, problem: null })
      state.lastGoodAt = Date.now()
    } catch (error) {
      state.reading = null
      state.source = null
      state.problem =
        error instanceof CheckFailed
          ? error.problem
          : { code: 'unreadable', title: "The check didn't finish", detail: 'Something went wrong in the plugin. See its log in Orca, then refresh.' }
      orca.log(`check failed: ${state.problem.code}${error instanceof CheckFailed ? '' : ` (${String(error)})`}`)
    }
    state.checking = false
    if (stopped.signal.aborted) return
    show()
    schedule(checkAgain ? 0 : minutes * 60_000)
    checkAgain = false
  }

  /** One check at a time; callers share the one that runs. */
  const refresh = (): Promise<void> => (running ??= check().finally(() => (running = undefined)))

  orca.panels.handle('state', () => ({ ...state }))
  orca.panels.handle('refresh', () => {
    void refresh()
    return { ...state }
  })
  orca.panels.handle('workspaces', async () => workspaceChoices(await listWorkspaces(orca.host), (await settings()).ssh !== ''))
  orca.commands.register('refresh', async () => {
    await refresh()
    return state.problem ? `${state.problem.title}. ${state.problem.detail}` : statusItem(state, Date.now()).text
  })
  orca.commands.register('open', openPanel)
  orca.settings.onDidChange(() => {
    // A running check still has the old settings.
    if (running) checkAgain = true
    else schedule(SETTINGS_PAUSE_MS)
  })

  stop = async () => {
    stopped.abort()
    clearTimeout(timer)
    await running
  }
  void refresh()
}

/** Waits for a running check, so its terminal is closed. */
export async function deactivate(): Promise<void> {
  await stop?.()
}

function openPanel(): Promise<string | undefined> {
  // A login shell finds the command where the person's own terminal does.
  return new Promise((done) => {
    execFile(IS_MAC ? '/bin/zsh' : '/bin/sh', ['-lc', OPEN_PANEL], { timeout: 15_000 }, (error) =>
      done(error ? 'Open the right sidebar and pick the gauge icon to see Spillover.' : undefined)
    )
  })
}
