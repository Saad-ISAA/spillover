// Needs Orca's test kit: run with `orca-ide plugin test` where the desktop app is installed.
import { assert, mockHost, mount, mountWorker, test } from 'orca/testing'
import * as panel from '../../src/panel'
import type { PanelState } from '../../src/protocol'
import { readSections } from '../../src/reading'
import { unpack } from '../../src/terminal-answer'
import * as worker from '../../src/worker'
import { payload, terminal } from '../answers'

const capabilities = ['workspace:read', 'terminal:send', 'terminal:read', 'settings:own']
const PICKED = { name: 'user@host', picked: true, why: 'Orca reports no focused workspace.' }
const good = (): PanelState => ({ rev: 1, checking: false, computer: PICKED, reading: readSections(unpack(payload())), problem: null, lastGoodAt: Date.now() })
const show = (state: PanelState) =>
  mount(panel, { host: mockHost({ capabilities, requests: { state: () => state, refresh: () => state, workspaces: () => [{ id: 'w1', label: 'garden, box' }] } }) })
const words = (p: Awaited<ReturnType<typeof show>>) => JSON.stringify(p.tree())

test('draws every section and says it only reads', async () => {
  const p = await show(good())
  const text = words(p)
  for (const part of ['Delegate gateway', 'Limits', 'Usage', 'Moves and resumes', 'Delegate savings', 'Garden Bot', '22% left', '1.5M tokens', 'Numbers from user@host, your pick. Orca reports no focused workspace.', 'This panel only reads']) {
    assert.ok(text.includes(part), part)
  }
  assert.deepEqual([p.errors, p.warnings, p.refusals], [[], [], []])
})

test('a failed check replaces the numbers', async () => {
  const p = await show(good())
  await p.post('state', { rev: 2, checking: false, computer: PICKED, reading: null, problem: { code: 'unreachable', title: "Couldn't check user@host", detail: 'x' }, lastGoodAt: Date.now() - 600_000 })
  const text = words(p)
  assert.ok(text.includes('No numbers from user@host') && text.includes("Couldn't check user@host") && text.includes('Last good reading'))
  assert.ok(!text.includes('Garden Bot') && !text.includes('% left'))
  assert.deepEqual([p.errors, p.warnings], [[], []])
})

test('picking a workspace saves it', async () => {
  const p = await show({ rev: 1, checking: false, computer: PICKED, reading: null, problem: { code: 'no-workspace', title: 'Pick a workspace', detail: 'x' }, lastGoodAt: null })
  await p.select({ type: 'Select' }, 'w1')
  assert.equal(p.host.data().settings.workspace, 'w1')
})

test('an answer that arrives late does not replace a newer state', async () => {
  const p = await show(good())
  await p.post('state', { rev: 3, checking: true, computer: null, reading: null, problem: null, lastGoodAt: null })
  await p.post('state', { ...good(), rev: 2 })
  const text = words(p)
  assert.ok(text.includes('Working out which computer to show'))
  assert.ok(!text.includes('user@host') && !text.includes('Garden Bot'))
})

const until = async (done: () => boolean) => {
  for (let i = 0; i < 1000 && !done(); i++) await new Promise((next) => setTimeout(next, 10))
  assert.ok(done(), 'it never happened')
}

test('the worker follows the focus, and the status item, the panel and the command agree', async () => {
  const focus = (workspaceId: string) => ({ workspaceId, branch: '', displayName: workspaceId, terminals: [] })
  const host = mockHost({
    capabilities,
    settings: { workspace: 'garden', ssh: 'user@host', spilloverPath: 'spillover', refreshMinutes: 5 },
    results: {
      'workspace.list': { workspaces: [{ id: 'w1', kind: 'folder', name: 'garden', path: '/Users/me/garden', branch: null, hostId: 'local' }], truncated: false },
      'workspace.readContext': focus('w1'),
      'terminal.create': { terminalId: 't1' },
      'terminal.read': { lines: [], truncated: false },
      'terminal.close': { closed: true },
      'statusBar.update': { ok: true }
    }
  })
  const w = await mountWorker(worker, { host })
  const created = () => host.callsOf('terminal.create') as { command: string }[]
  const answer = () => {
    const { command } = created().at(-1)!
    host.respond('terminal.read', { lines: terminal(command.match(/SPILLOVER ([0-9a-f]{16})/)![1]!, command, payload()), truncated: false })
  }
  const status = () => host.callsOf('statusBar.update').at(-1) as { text: string }
  const agree = async (name: string) => {
    const line = String(await w.command('refresh'))
    const state = await w.request('state')
    assert.ok(line.startsWith(`Numbers from ${name}`), line)
    assert.ok(status().text.toLowerCase().startsWith(`${name}: default `), status().text)
    assert.equal(state.computer?.name, name)
    assert.ok(state.reading)
  }
  try {
    await until(() => created().length === 1)
    answer()
    await agree('this computer')
    const before = created().length
    host.respond('terminal.read', { lines: [], truncated: false })
    host.respond('workspace.readContext', focus('elsewhere'))
    await w.emit('workspace.changed', { context: focus('elsewhere') })
    await until(() => created().length > before)
    assert.equal(status().text, 'user@host: checking')
    answer()
    await agree('user@host')
    assert.equal(host.callsOf('terminal.close').length, created().length)
    assert.deepEqual(w.refusals, [])
  } finally {
    await w.deactivate()
  }
})
