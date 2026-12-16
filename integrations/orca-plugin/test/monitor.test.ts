// The switch between computers, with every answer held back until the test gives it.
import assert from 'node:assert/strict'
import { afterEach, describe, test } from 'node:test'
import type { Host } from '../src/check.ts'
import type { Workspace } from '../src/follow.ts'
import { createMonitor, type MonitorSettings } from '../src/monitor.ts'
import type { PanelState } from '../src/protocol.ts'
import { statusItem, summary } from '../src/view.ts'
import { payload, terminal } from './answers.ts'

const WORKSPACES: Workspace[] = [
  { id: 'here', name: 'garden', path: '/Users/me/garden', hostId: 'local' },
  { id: 'here-too', name: 'meadow', path: '/Users/me/meadow', hostId: 'local' }
]
const MINUTE = 60_000
const at = (workspaceId: string) => ({ workspaceId })
const settle = async () => {
  for (let i = 0; i < 20; i++) await new Promise((next) => setImmediate(next))
}

type Terminal = { id: string; command: string; over: string | null; lines: string[]; closed: boolean }
type Held = { answer(value: unknown): void; fail(error: Error): void }

function setUp(over: Partial<MonitorSettings> = {}, start: { workspaceId?: string } | null = at('here')) {
  const world = {
    settings: { workspace: 'garden', spilloverPath: 'spillover', ssh: 'user@host', minutes: 5, ...over } as MonitorSettings,
    context: start as { workspaceId?: string } | null,
    list: { workspaces: WORKSPACES, truncated: false } as unknown,
    now: 1_000_000,
    /** While set, calls of that method wait in `held`. */
    hold: null as string | null,
    held: [] as Held[],
    terminals: [] as Terminal[],
    calls: [] as string[],
    states: [] as PanelState[],
    timers: [] as { at: number; run: () => void }[]
  }
  const sleepers = new Set<() => void>()
  const host = {
    async call(method: string, params: any) {
      world.calls.push(method)
      if (world.hold === method) return new Promise((answer, fail) => world.held.push({ answer, fail }))
      if (method === 'workspace.readContext') return world.context
      if (method === 'workspace.list') {
        if (world.list instanceof Error) throw world.list
        return world.list
      }
      if (method === 'terminal.create') {
        const id = `t${world.terminals.length}`
        world.terminals.push({ id, command: params.command, over: params.command.match(/ '([^' ]+)' 'sh -c /)?.[1] ?? null, lines: [], closed: false })
        return { terminalId: id }
      }
      const mine = world.terminals.find((t) => t.id === params.terminalId)
      assert.ok(mine, method)
      if (method === 'terminal.read') return { lines: mine.lines, truncated: false }
      assert.equal(method, 'terminal.close')
      mine.closed = true
      return { closed: true }
    }
  } as unknown as Host
  const monitor = createMonitor({
    host,
    settings: async () => world.settings,
    clock: {
      now: () => world.now,
      // A terminal is read again on each `tick`, or at once when its check is dropped.
      sleep: (_, signal) =>
        new Promise((done) => {
          const wake = () => (sleepers.delete(wake), done())
          sleepers.add(wake)
          signal.addEventListener('abort', wake)
        }),
      later(ms, run) {
        const timer = { at: world.now + ms, run }
        world.timers.push(timer)
        return () => void (world.timers = world.timers.filter((t) => t !== timer))
      }
    },
    changed: (state) => world.states.push(state),
    log: () => {}
  })
  const tick = async () => {
    await settle()
    for (const wake of [...sleepers]) wake()
    await settle()
  }
  /** Each computer's account has its own name, so mixed-up numbers show. */
  const answer = async (t: Terminal) => {
    const nonce = t.command.match(/SPILLOVER ([0-9a-f]{16})/)![1]!
    const limits = JSON.stringify({ accounts: [{ account: { id: 'default', name: t.over ?? 'Mine' }, isDefault: true, outOfRoom: false, runningChats: 0, windows: [] }] })
    t.lines = terminal(nonce, t.command, payload({ limit_forecast: { body: limits } }))
    await tick()
  }
  const fail = async (t: Terminal, text: string) => {
    const nonce = t.command.match(/SPILLOVER ([0-9a-f]{16})/)![1]!
    t.lines = [`<<SPILLOVER:${nonce}:SSH>>`, text, `<<SPILLOVER:${nonce}:SSH:255>>`]
    await tick()
  }
  const pass = async (ms: number) => {
    world.now += ms
    const due = world.timers.filter((t) => t.at <= world.now)
    world.timers = world.timers.filter((t) => t.at > world.now)
    for (const { run } of due) run()
    await settle()
  }
  const move = async (context: { workspaceId?: string } | null) => {
    world.context = context
    monitor.focusMoved(context)
    await settle()
  }
  /** What is on screen: the computer, and the account its numbers are from. */
  const shown = () => {
    const { computer, reading } = monitor.state()
    const account = reading && (reading.limits.ok ? reading.limits.value[0]!.name : assert.fail(reading.limits.why))
    return [computer?.name ?? null, account]
  }
  running = { monitor, world }
  return { world, monitor, tick, answer, fail, pass, move, shown, last: () => world.terminals.at(-1)! }
}

const ACCOUNT: Record<string, string> = { 'this computer': 'Mine', 'user@host': 'user@host', 'other@host': 'other@host' }
let running: { monitor: ReturnType<typeof createMonitor>; world: { states: PanelState[]; terminals: Terminal[] } }

// Holds for every test: no state ever had one computer's numbers under another's name, and no
// terminal stays open.
afterEach(async () => {
  for (const state of [...running.world.states, running.monitor.state()]) {
    if (!state.reading) continue
    assert.ok(state.computer, 'numbers without a computer')
    assert.equal(state.reading.limits.ok && state.reading.limits.value[0]!.name, ACCOUNT[state.computer.name])
    assert.ok(statusItem(state, Date.now()).text.toLowerCase().startsWith(`${state.computer.name}: `))
    assert.ok(summary(state, Date.now()).startsWith(`Numbers from ${state.computer.name}`))
  }
  await running.monitor.stop()
  assert.ok(running.world.terminals.every((t) => t.closed), 'a terminal stayed open')
})

describe('following the focus', () => {
  test('a workspace on this computer reads this computer', async () => {
    const { monitor, answer, last, shown } = setUp()
    void monitor.refresh()
    await settle()
    assert.deepEqual(shown(), ['this computer', null])
    assert.equal(last().over, null)
    await answer(last())
    assert.deepEqual(shown(), ['this computer', 'Mine'])
  })

  test('a workspace Orca does not place reads the pick, and no focus says so', async () => {
    for (const context of [at('elsewhere'), {}, null]) {
      const { monitor, answer, last, shown } = setUp({}, context)
      void monitor.refresh()
      await settle()
      assert.equal(last().over, 'user@host')
      await answer(last())
      assert.deepEqual(shown(), ['user@host', 'user@host'])
      assert.equal(monitor.state().computer!.picked, true)
      if (context === null) assert.match(monitor.state().computer!.why, /no focused workspace/)
      await monitor.stop()
    }
  })

  test('nothing picked shows this computer and says so', async () => {
    const { monitor, answer, last, shown } = setUp({ ssh: '' }, at('elsewhere'))
    void monitor.refresh()
    await settle()
    await answer(last())
    assert.deepEqual(shown(), ['this computer', 'Mine'])
    assert.match(monitor.state().computer!.why, /No other computer is picked/)
  })

  test('moving between two workspaces on this computer keeps its numbers without a new check', async () => {
    const { monitor, world, answer, last, move, shown } = setUp()
    void monitor.refresh()
    await settle()
    await answer(last())
    await move(at('here-too'))
    assert.deepEqual([...shown(), world.terminals.length], ['this computer', 'Mine', 1])
  })

  test('the event for a terminal that opened changes nothing', async () => {
    const { monitor, world, answer, last, move } = setUp()
    void monitor.refresh()
    await settle()
    await answer(last())
    const before = [world.states.length, world.calls.length]
    await move(at('here'))
    assert.deepEqual([world.states.length, world.calls.length], before)
  })
})

describe('switching', () => {
  test('takes the old numbers down at once, before Orca has even listed its workspaces', async () => {
    const { monitor, world, answer, last, move, shown } = setUp()
    void monitor.refresh()
    await settle()
    await answer(last())
    world.hold = 'workspace.list'
    await move(at('elsewhere'))
    assert.deepEqual(shown(), [null, null])
    world.hold = null
    world.held[0]!.answer(world.list)
    await settle()
    assert.deepEqual(shown(), ['user@host', null])
    assert.equal(monitor.state().lastGoodAt, null)
  })

  test('fast, to the pick and back, ignores the late answers of both', async () => {
    const { monitor, world, answer, move, shown } = setUp()
    void monitor.refresh()
    await settle()
    await move(at('elsewhere'))
    await move(at('here'))
    const [here, there, again] = world.terminals
    assert.deepEqual([here!.over, there!.over, again!.over], [null, 'user@host', null])
    assert.deepEqual([here!.closed, there!.closed, again!.closed], [true, true, false])
    await answer(here!)
    await answer(there!)
    assert.deepEqual(shown(), ['this computer', null])
    await answer(again!)
    assert.deepEqual(shown(), ['this computer', 'Mine'])
  })

  test('fast, to this computer and back, ignores the late answers of both', async () => {
    const { monitor, world, answer, move, shown } = setUp({}, at('elsewhere'))
    void monitor.refresh()
    await settle()
    await move(at('here'))
    await move(at('elsewhere'))
    const [there, here, again] = world.terminals
    await answer(there!)
    await answer(here!)
    assert.deepEqual(shown(), ['user@host', null])
    await answer(again!)
    assert.deepEqual(shown(), ['user@host', 'user@host'])
  })

  test('an answer whose read was under way when the focus moved is ignored', async () => {
    const { monitor, world, tick, answer, last, move, shown } = setUp()
    void monitor.refresh()
    await settle()
    const here = last()
    world.hold = 'terminal.read'
    await tick()
    world.hold = null
    await move(at('elsewhere'))
    const nonce = here.command.match(/SPILLOVER ([0-9a-f]{16})/)![1]!
    world.held[0]!.answer({ lines: terminal(nonce, here.command, payload()), truncated: false })
    await settle()
    assert.deepEqual(shown(), ['user@host', null])
    await answer(last())
    assert.deepEqual(shown(), ['user@host', 'user@host'])
  })

  test('workspace lists that arrive in the wrong order: the newest focus wins', async () => {
    const { monitor, world, answer, last, move, shown } = setUp()
    void monitor.refresh()
    await settle()
    await answer(last())
    world.hold = 'workspace.list'
    await move(at('elsewhere'))
    await move(at('here-too'))
    world.held[1]!.answer(world.list)
    await settle()
    world.held[0]!.answer(world.list)
    await settle()
    assert.deepEqual([...shown(), world.terminals.length], ['this computer', 'Mine', 1])
  })

  test('an answer that comes while Orca still lists its workspaces is not shown', async () => {
    const { monitor, world, answer, last, move, shown } = setUp()
    void monitor.refresh()
    await settle()
    world.hold = 'workspace.list'
    await move(at('elsewhere'))
    await answer(last())
    assert.deepEqual([...shown(), monitor.state().lastGoodAt], [null, null, null])
    world.hold = null
    world.held[0]!.answer(world.list)
    await settle()
    assert.deepEqual(shown(), ['user@host', null])
  })

  test('an event about the same focus beats an older answer about another one', async () => {
    const { monitor, world, answer, last, move, shown } = setUp()
    void monitor.refresh()
    await settle()
    await answer(last())
    world.hold = 'workspace.readContext'
    void monitor.refresh()
    await settle()
    await move(at('here'))
    world.held[0]!.answer(at('elsewhere'))
    await settle()
    assert.deepEqual([...shown(), last().over], ['this computer', 'Mine', null])
  })

  test('back to a computer read a moment ago shows its own numbers with their age, and reads again when they are old', async () => {
    const { monitor, world, answer, last, move, pass, shown } = setUp()
    void monitor.refresh()
    await settle()
    await answer(last())
    const readAt = world.now
    await move(at('elsewhere'))
    await answer(last())
    world.now += 2 * MINUTE
    await move(at('here'))
    assert.deepEqual([...shown(), monitor.state().lastGoodAt, world.terminals.length], ['this computer', 'Mine', readAt, 2])
    await pass(3 * MINUTE)
    assert.equal(world.terminals.length, 3)
    assert.equal(last().over, null)
  })

  test('while ssh asks a question: its terminal is closed, nothing is typed and nothing of it is shown', async () => {
    const { monitor, world, tick, answer, last, move, shown } = setUp({}, at('elsewhere'))
    void monitor.refresh()
    await settle()
    const there = last()
    there.lines = ['Are you sure you want to continue connecting (yes/no/[fingerprint])?']
    await tick()
    assert.deepEqual(shown(), ['user@host', null])
    await move(at('here'))
    assert.equal(there.closed, true)
    await answer(last())
    assert.deepEqual([...shown(), monitor.state().problem], ['this computer', 'Mine', null])
    assert.deepEqual([...new Set(world.calls)].sort(), ['terminal.close', 'terminal.create', 'terminal.read', 'workspace.list', 'workspace.readContext'])
  })
})

describe('start-up', () => {
  test('a focus event beats the older answer about the focus', async () => {
    const { monitor, world, answer, last, move, shown } = setUp()
    world.hold = 'workspace.readContext'
    void monitor.refresh()
    await settle()
    world.hold = null
    await move(at('elsewhere'))
    world.held[0]!.answer(at('here'))
    await settle()
    assert.equal(world.terminals.length, 1)
    await answer(last())
    assert.deepEqual(shown(), ['user@host', 'user@host'])
  })

  test('without an answer about the focus the pick is shown, with the reason', async () => {
    const { monitor, world } = setUp()
    world.hold = 'workspace.readContext'
    void monitor.refresh()
    await settle()
    world.held[0]!.fail(new Error('timeout'))
    await settle()
    assert.deepEqual([monitor.state().computer!.name, monitor.state().computer!.why], ['user@host', "Orca didn't say which workspace is focused."])
  })
})

describe('failures', () => {
  test('ssh failing names that computer and never shows this one instead', async () => {
    const { monitor, world, answer, fail, last, move, shown } = setUp()
    void monitor.refresh()
    await settle()
    await answer(last())
    await move(at('elsewhere'))
    await fail(last(), 'ssh: connect to host host port 22: Connection timed out')
    assert.deepEqual(shown(), ['user@host', null])
    assert.equal(monitor.state().problem!.title, "Couldn't reach user@host")
    assert.match(summary(monitor.state(), world.now), /^No numbers from user@host, your pick\./)
    assert.equal(statusItem(monitor.state(), world.now).text, 'user@host: no data')
    assert.equal(world.terminals.length, 2)
  })

  test('a check that fails takes the numbers down and keeps when they were read; switching back tries again', async () => {
    const { monitor, world, answer, fail, last, move, pass, shown } = setUp({}, at('elsewhere'))
    void monitor.refresh()
    await settle()
    await answer(last())
    const readAt = world.now
    await pass(5 * MINUTE)
    assert.deepEqual(shown(), ['user@host', 'user@host'])
    await fail(last(), 'Permission denied (publickey).')
    assert.deepEqual([...shown(), monitor.state().lastGoodAt, monitor.state().problem!.code], ['user@host', null, readAt, 'ssh-auth'])
    await move(at('here'))
    assert.equal(monitor.state().problem, null)
    await move(at('elsewhere'))
    assert.deepEqual([...shown(), monitor.state().problem, world.terminals.length], ['user@host', null, null, 4])
  })

  test('workspace.list failing: the pick is named, nothing else is read, and it tries again in a minute', async () => {
    const { monitor, world, answer, last, pass, shown } = setUp()
    const list = world.list
    world.list = new Error('unavailable')
    void monitor.refresh()
    await settle()
    assert.deepEqual(shown(), ['user@host', null])
    assert.equal(monitor.state().problem!.title, "Couldn't check user@host")
    assert.match(monitor.state().computer!.why, /couldn't list/)
    assert.equal(world.terminals.length, 0)
    world.list = list
    await pass(MINUTE)
    await answer(last())
    assert.deepEqual(shown(), ['this computer', 'Mine'])
  })
})

describe('changing the settings', () => {
  test('another pick drops the old numbers at once and ignores the old answer', async () => {
    const { monitor, world, answer, last, pass, shown } = setUp({}, at('elsewhere'))
    void monitor.refresh()
    await settle()
    const old = last()
    world.settings = { ...world.settings, ssh: 'other@host' }
    monitor.settingsChanged()
    await settle()
    assert.deepEqual(shown(), [null, null])
    await answer(old)
    assert.deepEqual(shown(), [null, null])
    await pass(500)
    assert.deepEqual(shown(), ['other@host', null])
    await answer(last())
    assert.deepEqual(shown(), ['other@host', 'other@host'])
  })

  test('a decision that was made with the old pick is dropped', async () => {
    const { monitor, world, pass, shown } = setUp({}, at('elsewhere'))
    world.hold = 'workspace.list'
    void monitor.refresh()
    await settle()
    world.settings = { ...world.settings, ssh: 'other@host' }
    monitor.settingsChanged()
    world.hold = null
    world.held[0]!.answer(world.list)
    await settle()
    assert.deepEqual([...shown(), world.terminals.length], [null, null, 0])
    await pass(500)
    assert.deepEqual(shown(), ['other@host', null])
  })

  test('removing the pick goes to this computer, and kept numbers are not used again', async () => {
    const { monitor, world, answer, last, pass, shown } = setUp({}, at('elsewhere'))
    void monitor.refresh()
    await settle()
    await answer(last())
    world.settings = { ...world.settings, ssh: '' }
    monitor.settingsChanged()
    await pass(500)
    assert.deepEqual(shown(), ['this computer', null])
    world.settings = { ...world.settings, ssh: 'user@host' }
    monitor.settingsChanged()
    await pass(500)
    assert.deepEqual(shown(), ['user@host', null])
  })
})

test('refresh waits for the numbers, shares a check that runs and never lowers the version of a state', async () => {
  const { monitor, world, answer, last } = setUp()
  let done = 0
  const both = [monitor.refresh(), monitor.refresh()].map((r) => r.then(() => done++))
  await settle()
  assert.deepEqual([done, world.terminals.length], [0, 1])
  await answer(last())
  await Promise.all(both)
  assert.ok(monitor.state().reading)
  const revs = world.states.map((s) => s.rev)
  assert.deepEqual(revs, [...new Set(revs)].sort((a, b) => a - b))
})
