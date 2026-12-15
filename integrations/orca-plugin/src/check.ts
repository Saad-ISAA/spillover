// One check: pick the workspace, open a terminal there with the command, wait for the answer and
// close the terminal. Orca lets a plugin type only into the focused workspace, so a terminal is
// opened per check instead of typing into an old one.
import { randomBytes } from 'node:crypto'
import type { OrcaWorkerApi } from 'orca/worker'
import type { Reading, WorkspaceChoice } from './protocol.ts'
import { CheckFailed, readSections, shownText } from './reading.ts'
import { checkCommand, findAnswer, quotePath, unpack } from './terminal-answer.ts'

export type Host = Pick<OrcaWorkerApi['host'], 'call'>
export type CheckSettings = { workspace: string; host: string; spilloverPath: string }
export type Workspace = { id: string; name: string; path: string; project?: string | null; hostId: string | null }
export type Clock = { now(): number; sleep(ms: number): Promise<void> }

const TITLE = 'Spillover check'
const GIVE_UP_AFTER_MS = 90_000
const MAX_LINES = 2000
const RETRYABLE = new Set(['rate_limited', 'timeout', 'unavailable'])

const failure = (error: unknown): { code: string; message: string; retryAfterMs?: number } =>
  error as { code: string; message: string; retryAfterMs?: number }

function unreachable(error: unknown): CheckFailed {
  const reason = shownText(String(failure(error)?.message ?? error), 200)
  return new CheckFailed('unreachable', "Couldn't reach that machine", `Orca could not use a terminal there: ${reason}. Check that the host is connected in Orca, then refresh.`)
}

/** The workspace the settings name, by id first, then by path or name. */
export function pickWorkspace(workspaces: readonly Workspace[], settings: CheckSettings): Workspace {
  const wanted = settings.workspace.trim()
  const host = settings.host.trim()
  if (!wanted) {
    throw new CheckFailed('no-workspace', 'Pick a workspace', 'Choose any workspace on the machine where Spillover runs. Each check opens a terminal there for a few seconds.')
  }
  const onHost = workspaces.filter((w) => !host || (w.hostId ?? 'local') === host)
  for (const matches of [
    onHost.filter((w) => w.id === wanted),
    onHost.filter((w) => w.path === wanted),
    onHost.filter((w) => w.name === wanted)
  ]) {
    if (matches.length === 1) return matches[0]!
    if (matches.length > 1) {
      throw new CheckFailed('workspace-ambiguous', 'More than one workspace matches', 'Pick one below, or set the host in the plugin\'s settings.')
    }
  }
  throw new CheckFailed(
    'workspace-not-found',
    'Workspace not found',
    'Orca has no workspace like the one in the settings. Its host may be disconnected, or the workspace was removed. Pick another below.'
  )
}

export async function listWorkspaces(host: Host): Promise<Workspace[]> {
  try {
    return (await host.call('workspace.list')).workspaces
  } catch (error) {
    throw unreachable(error)
  }
}

/** Workspaces for the panel's picker, other machines first: Spillover's host is usually one. */
export function workspaceChoices(workspaces: readonly Workspace[]): WorkspaceChoice[] {
  const isLocal = (w: Workspace) => (w.hostId ?? 'local') === 'local'
  return [...workspaces]
    .sort((a, b) => Number(isLocal(a)) - Number(isLocal(b)) || a.name.localeCompare(b.name))
    .slice(0, 500)
    .map((w) => ({
      id: w.id,
      label: [shownText(w.name), w.project && w.project !== w.name ? shownText(w.project) : '', isLocal(w) ? 'this computer' : shownText(w.hostId)]
        .filter(Boolean)
        .join(', ')
    }))
}

export async function runCheck(host: Host, settings: CheckSettings, clock: Clock, signal: AbortSignal): Promise<Reading> {
  const path = quotePath(settings.spilloverPath || 'spillover')
  if (path === null) {
    throw new CheckFailed('bad-path', "The Spillover command can't be used", "Give a path without quotes, backslashes or a leading dash in the plugin's settings.")
  }
  const workspace = pickWorkspace(await listWorkspaces(host), settings)
  const nonce = randomBytes(8).toString('hex')
  let terminalId: string
  try {
    terminalId = (
      await host.call('terminal.create', { workspaceId: workspace.id, title: TITLE, command: checkCommand(path, nonce) })
    ).terminalId
  } catch (error) {
    throw unreachable(error)
  }
  try {
    return readSections(unpackOrFail(await waitForAnswer(host, terminalId, nonce, clock, signal)))
  } finally {
    // If Orca refuses, the terminal ends by itself a minute after it answered.
    await host.call('terminal.close', { terminalId }).catch(() => undefined)
  }
}

async function waitForAnswer(host: Host, terminalId: string, nonce: string, clock: Clock, signal: AbortSignal): Promise<string> {
  const giveUpAt = clock.now() + GIVE_UP_AFTER_MS
  let wait = 1000
  while (clock.now() < giveUpAt && !signal.aborted) {
    await clock.sleep(wait)
    wait = 1500
    let lines: readonly string[]
    try {
      lines = (await host.call('terminal.read', { terminalId, maxLines: MAX_LINES })).lines
    } catch (error) {
      if (!RETRYABLE.has(failure(error).code)) throw unreachable(error)
      wait = Math.max(wait, failure(error).retryAfterMs ?? 0)
      continue
    }
    const answer = findAnswer(lines, nonce)
    if (answer.state === 'found') return answer.payload
    if (answer.state === 'cut') throw unreadable()
  }
  throw new CheckFailed('timed-out', 'No answer from that machine', 'The terminal opened, but Spillover did not answer within 90 seconds. Refresh to try again.')
}

const unreadable = () => new CheckFailed('unreadable', "Couldn't read the answer", 'The terminal returned something other than a complete answer. Refresh to try again.')

function unpackOrFail(payload: string) {
  try {
    return unpack(payload)
  } catch {
    throw unreadable()
  }
}
