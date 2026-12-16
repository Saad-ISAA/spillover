import assert from 'node:assert/strict'
import { describe, test } from 'node:test'
import { CheckFailed } from '../src/reading.ts'
import { pickWorkspace, runCheck, workspaceChoices, type CheckSettings, type Host, type Workspace } from '../src/check.ts'
import { payload, terminal } from './answers.ts'

const WORKSPACES: Workspace[] = [
  { id: 'w1', name: 'garden', path: '/Users/me/garden', hostId: 'local' },
  { id: 'w2', name: 'garden', path: '/srv/garden', project: 'plants', hostId: 'runtime:box' },
  { id: 'w3', name: 'orchard', path: '/srv/orchard', hostId: 'runtime:box' }
]
const SETTINGS: CheckSettings = { workspace: 'orchard', host: '', spilloverPath: 'spillover', ssh: '' }
const orcaError = (code: string, message = code, retryAfterMs?: number) => Object.assign(new Error(message), { code, retryAfterMs })

/** A host whose terminal answers with `reads`, one per read; the last one repeats. */
function fakeHost(reads: ((nonce: string, command: string) => string[] | Error)[], create?: Error) {
  const calls: { method: string; params: any }[] = []
  let command = ''
  const host = {
    async call(method: string, params: any) {
      calls.push({ method, params })
      if (method === 'workspace.list') return { workspaces: WORKSPACES, truncated: false }
      if (method === 'terminal.create') {
        if (create) throw create
        command = params.command
        return { terminalId: 'mine' }
      }
      if (method === 'terminal.read') {
        const next = (reads.length > 1 ? reads.shift()! : reads[0]!)(command.split(' ').pop()!, command)
        if (next instanceof Error) throw next
        return { lines: next, truncated: false }
      }
      if (method === 'terminal.close') return { closed: true }
      throw orcaError('unknown_method')
    }
  } as unknown as Host
  return { host, calls, of: (method: string) => calls.filter((c) => c.method === method) }
}
function fakeClock() {
  let at = 0
  const slept: number[] = []
  return { slept, now: () => at, sleep: async (ms: number) => void (slept.push(ms), (at += ms)) }
}
const run = (host: Host, settings = SETTINGS, clock = fakeClock()) => runCheck(host, settings, clock, new AbortController().signal)
const problemOf = async (promise: Promise<unknown>) => {
  const error = await promise.then(() => assert.fail('expected a failure'), (e) => e)
  assert.ok(error instanceof CheckFailed, String(error))
  return error.problem
}
const answered = (nonce: string, command: string) => terminal(nonce, command, payload())
const typed = (_: string, command: string) => [`me@box:~$ ${command}`]

describe('a check', () => {
  test('opens one terminal in the chosen workspace, reads only that one and closes it', async () => {
    const { host, calls, of } = fakeHost([() => [], typed, answered])
    const { reading, source } = await run(host)
    assert.deepEqual([reading.version, source], ['0.1.29', 'runtime:box'])
    assert.deepEqual(calls.map((c) => c.method), ['workspace.list', 'terminal.create', 'terminal.read', 'terminal.read', 'terminal.read', 'terminal.close'])
    assert.equal(of('terminal.create')[0]!.params.workspaceId, 'w3')
    assert.ok([...of('terminal.read'), ...of('terminal.close')].every((c) => c.params.terminalId === 'mine'))
  })

  test('waits as long as Orca asks when it is called too often', async () => {
    const clock = fakeClock()
    const { host } = fakeHost([() => orcaError('rate_limited', 'slow down', 9000), answered])
    await run(host, SETTINGS, clock)
    assert.deepEqual(clock.slept, [1000, 9000])
  })

  test('a host that is not connected', async () => {
    const { host, of } = fakeHost([], orcaError('unavailable', 'the host that owns this is not connected'))
    const problem = await problemOf(run(host))
    assert.equal(problem.code, 'unreachable')
    assert.match(problem.detail, /not connected/)
    assert.equal(of('terminal.close').length, 0)
  })

  for (const [name, read, code] of [
    ['a terminal that went away', () => orcaError('action_failed', 'no live terminal has this id'), 'unreachable'],
    ['no answer', typed, 'timed-out'],
    ['garbage between the markers', (n: string, c: string) => terminal(n, c, 'bash: gzip: command not found'), 'unreadable'],
    ['an answer whose start scrolled away', (n: string, c: string) => terminal(n, c, payload()).slice(-5), 'unreadable']
  ] as const) {
    test(`${name} is an error, and the terminal is still closed`, async () => {
      const { host, of } = fakeHost([read])
      assert.equal((await problemOf(run(host))).code, code)
      assert.equal(of('terminal.close').length, 1)
    })
  }

  test('a path that cannot be quoted never reaches a terminal', async () => {
    const { host, calls } = fakeHost([answered])
    assert.equal((await problemOf(run(host, { ...SETTINGS, spilloverPath: 'x\\y' }))).code, 'bad-path')
    assert.equal(calls.length, 0)
  })
})

describe('a check over SSH', () => {
  const SSH: CheckSettings = { ...SETTINGS, workspace: 'garden', ssh: 'user@host' }
  const nonceIn = (command: string) => command.match(/SPILLOVER ([0-9a-f]{16}) /)![1]!
  const ended = (exit: number | string, text: string) => (_: string, command: string) =>
    [`me@mac ~ % ${command}`, `<<SPILLOVER:${nonceIn(command)}:SSH>>`, ...text.split('\n'), `<<SPILLOVER:${nonceIn(command)}:SSH:${exit}>>`]

  test('opens its terminal on this computer and names the far machine', async () => {
    const { host, of } = fakeHost([typed, (_, command) => terminal(nonceIn(command), command, payload())])
    const { reading, source } = await run(host, SSH)
    assert.deepEqual([reading.version, source], ['0.1.29', 'user@host over SSH'])
    const { workspaceId, command } = of('terminal.create')[0]!.params
    assert.equal(workspaceId, 'w1')
    assert.match(command, / -- "\$3" "\$4" .*'user@host'/)
    assert.equal(of('terminal.close').length, 1)
  })

  test('a destination that cannot be used opens no terminal, and reads no other machine', async () => {
    for (const ssh of [' ', '-oProxyCommand=x', 'user@host -v', "user@ho'st", 'user@host;id', '$(id)@host', 'user@host\nid']) {
      const { host, calls } = fakeHost([answered])
      assert.equal((await problemOf(run(host, { ...SSH, ssh }))).code, 'bad-destination')
      assert.equal(calls.length, 0)
    }
  })

  test('a workspace on another host is refused, whatever the host setting says', async () => {
    const { host, of } = fakeHost([answered])
    assert.equal((await problemOf(run(host, { ...SSH, workspace: 'orchard', host: 'runtime:box' }))).code, 'workspace-not-local')
    assert.equal(of('terminal.create').length, 0)
  })

  for (const [name, read, code] of [
    ['ssh failing', ended(255, 'Host key verification failed.'), 'ssh-host-key-unknown'],
    ['ssh ending without an answer', ended(1, 'This account is currently not available.'), 'ssh-failed'],
    ['ssh never ending', typed, 'timed-out']
  ] as const) {
    test(`${name} is an error, and the terminal is still closed`, async () => {
      const { host, of } = fakeHost([read])
      const clock = fakeClock()
      assert.equal((await problemOf(run(host, SSH, clock))).code, code)
      assert.ok(clock.now() < 95_000)
      assert.equal(of('terminal.close').length, 1)
    })
  }

  test('the picker offers only this computer', () => {
    assert.deepEqual(workspaceChoices(WORKSPACES, true).map((c) => c.id), ['w1'])
  })
})

describe('picking the workspace', () => {
  const pick = (workspace: string, host = '') => pickWorkspace(WORKSPACES, { ...SETTINGS, workspace, host })
  const code = (workspace: string, host?: string) => {
    try {
      return pick(workspace, host).id
    } catch (error) {
      return (error as CheckFailed).problem.code
    }
  }
  test('by id, path or name, with the host to tell two apart', () => {
    assert.equal(code('w1'), 'w1')
    assert.equal(code('/srv/garden'), 'w2')
    assert.equal(code(' orchard '), 'w3')
    assert.equal(code('garden', 'runtime:box'), 'w2')
    assert.equal(code('garden'), 'workspace-ambiguous')
    assert.equal(code(''), 'no-workspace')
    assert.equal(code('orchard', 'local'), 'workspace-not-found')
  })

  test('the list puts other machines first', () => {
    assert.deepEqual(workspaceChoices(WORKSPACES).map((c) => c.label), ['garden, plants, runtime:box', 'orchard, runtime:box', 'garden, this computer'])
  })
})
