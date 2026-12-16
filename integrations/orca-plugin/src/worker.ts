// Runs in the Orca desktop app: follows the focused workspace, checks on a timer and keeps the status bar item and the panel current.
import { execFile } from 'node:child_process'
import { setTimeout as setTimeoutAsync } from 'node:timers/promises'
import type { OrcaWorkerApi } from 'orca/worker'
import { listWorkspaces, workspaceChoices } from './check.ts'
import { createMonitor } from './monitor.ts'
import { statusItem, summary } from './view.ts'

const PANEL = 'insights'
/** Opens the panel as a person would from a terminal: plugins have no call for it. The command is
 *  `orca` on a Mac and `orca-ide` on Linux. A folder install's key is `local.spillover`. */
const IS_MAC = process.platform === 'darwin'
const OPEN_PANEL = `exec ${IS_MAC ? 'orca' : 'orca-ide'} plugin open local.spillover --panel ${PANEL}`

let stop: (() => Promise<void>) | undefined

export default function activate(orca: OrcaWorkerApi): void {
  const monitor = createMonitor({
    host: orca.host,
    async settings() {
      const all = await orca.settings.get()
      const text = (key: string) => String(all[key] ?? '')
      const minutes = typeof all.refreshMinutes === 'number' ? all.refreshMinutes : 5
      return { workspace: text('workspace'), spilloverPath: text('spilloverPath'), ssh: text('ssh'), minutes: Math.min(120, Math.max(1, minutes)) }
    },
    clock: {
      now: Date.now,
      sleep: (ms, signal) => setTimeoutAsync(ms, undefined, { signal }).catch(() => undefined),
      later(ms, run) {
        const timer = setTimeout(run, ms)
        return () => clearTimeout(timer)
      }
    },
    changed(state) {
      orca.panels.post('state', state)
      orca.host.call('statusBar.update', { id: 'limit', ...statusItem(state, Date.now()) }).catch((error: unknown) => orca.log(`status bar: ${String(error)}`))
    },
    log: (line) => orca.log(line)
  })

  orca.panels.handle('state', () => monitor.state())
  orca.panels.handle('refresh', () => {
    void monitor.refresh()
    return monitor.state()
  })
  orca.panels.handle('workspaces', async () => workspaceChoices((await listWorkspaces(orca.host)).workspaces))
  orca.commands.register('refresh', async () => {
    await monitor.refresh()
    return summary(monitor.state(), Date.now())
  })
  orca.commands.register('open', openPanel)
  orca.settings.onDidChange(() => monitor.settingsChanged())
  orca.events.on('workspace.changed', ({ context }) => monitor.focusMoved(context))

  stop = monitor.stop
  void monitor.refresh()
}

/** Waits for running checks, so their terminals are closed. */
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
