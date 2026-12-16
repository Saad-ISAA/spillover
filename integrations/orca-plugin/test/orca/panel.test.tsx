// Needs Orca's test kit: run with `orca-ide plugin test` where the desktop app is installed.
import { assert, mockHost, mount, mountWorker, test } from 'orca/testing'
import * as panel from '../../src/panel'
import type { PanelState } from '../../src/protocol'
import { readSections } from '../../src/reading'
import { unpack } from '../../src/terminal-answer'
import * as worker from '../../src/worker'
import { payload, terminal } from '../answers'

const capabilities = ['workspace:read', 'terminal:send', 'terminal:read', 'settings:own']
const good = (): PanelState => ({ checking: false, reading: readSections(unpack(payload())), problem: null, source: 'user@host over SSH', lastGoodAt: Date.now() })
const show = (state: PanelState) =>
  mount(panel, { host: mockHost({ capabilities, requests: { state: () => state, refresh: () => state, workspaces: () => [{ id: 'w1', label: 'garden, box' }] } }) })
const words = (p: Awaited<ReturnType<typeof show>>) => JSON.stringify(p.tree())

test('draws every section and says it only reads', async () => {
  const p = await show(good())
  const text = words(p)
  for (const part of ['Delegate gateway', 'Limits', 'Usage', 'Moves and resumes', 'Delegate savings', 'Garden Bot', '22% left', '1.5M tokens', 'Numbers from user@host over SSH', 'This panel only reads']) {
    assert.ok(text.includes(part), part)
  }
  assert.deepEqual([p.errors, p.warnings, p.refusals], [[], [], []])
})

test('a failed check replaces the numbers', async () => {
  const p = await show(good())
  await p.post('state', { checking: false, reading: null, problem: { code: 'unreachable', title: "Couldn't reach that machine", detail: 'x' }, source: null, lastGoodAt: Date.now() - 600_000 })
  const text = words(p)
  assert.ok(text.includes("Couldn't reach that machine") && text.includes('Last good reading'))
  assert.ok(!text.includes('Garden Bot') && !text.includes('% left'))
  assert.deepEqual([p.errors, p.warnings], [[], []])
})

test('picking a workspace saves it', async () => {
  const p = await show({ checking: false, reading: null, problem: { code: 'no-workspace', title: 'Pick a workspace', detail: 'x' }, source: null, lastGoodAt: null })
  await p.select({ type: 'Select' }, 'w1')
  assert.equal(p.host.data().settings.workspace, 'w1')
})

test('the worker checks at start, updates the status item and closes its terminal', async () => {
  const host = mockHost({
    capabilities,
    settings: { workspace: 'garden', host: '', spilloverPath: 'spillover', refreshMinutes: 5 },
    results: {
      'workspace.list': { workspaces: [{ id: 'w1', kind: 'folder', name: 'garden', path: '/srv/garden', branch: null, hostId: 'runtime:box' }], truncated: false },
      'terminal.create': { terminalId: 't1' },
      'terminal.read': { lines: [], truncated: false },
      'terminal.close': { closed: true },
      'statusBar.update': { ok: true }
    }
  })
  const w = await mountWorker(worker, { host, commands: ['open', 'refresh'] })
  try {
    while (!host.callsOf('terminal.create').length) await new Promise((done) => setTimeout(done, 10))
    const { command } = host.callsOf('terminal.create')[0] as { command: string }
    host.respond('terminal.read', { lines: terminal(command.split(' ').pop()!, command, payload()), truncated: false })
    const text = String(await w.command('refresh'))
    assert.ok(text.startsWith('Default '), text)
    assert.equal(host.callsOf('terminal.create').length, 1)
    assert.equal(host.callsOf('terminal.close').length, 1)
    const status = host.callsOf('statusBar.update').at(-1) as { text: string }
    assert.ok(status.text.endsWith('gateway up'), status.text)
    assert.deepEqual(w.refusals, [])
  } finally {
    await w.deactivate()
  }
})
