// One check: pick the workspace, open a terminal there with the command, wait for the answer and
// close the terminal. Orca lets a plugin type only into the focused workspace, so a terminal is
// opened per check instead of typing into an old one.
import { randomBytes } from 'node:crypto'
import type { OrcaWorkerApi } from 'orca/worker'
import type { Reading, WorkspaceChoice } from './protocol.ts'
import { CheckFailed, readSections, shownText } from './reading.ts'
import { findSshEnd, sshCheckCommand, sshDestination, sshProblem } from './ssh.ts'
import { checkCommand, findAnswer, quotePath, unpack } from './terminal-answer.ts'

export type Host = Pick<OrcaWorkerApi['host'], 'call'>
export type CheckSettings = { workspace: string; host: string; spilloverPath: string; ssh: string }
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

const isLocal = (w: Workspace) => (w.hostId ?? 'local') === 'local'

/** Where the check's terminal opens, and which machine it reads. Over SSH the terminal must be on
 *  this computer, whose ssh keys and config the person set up; the host setting plays no part. */
function target(workspaces: readonly Workspace[], settings: CheckSettings, destination: string | null) {
  if (destination === null) {
    const workspace = pickWorkspace(workspaces, settings)
    return { workspace, source: isLocal(workspace) ? 'this computer' : shownText(workspace.hostId) }
  }
  const source = `${destination} over SSH`
  const anyHost = { ...settings, host: '' }
  try {
    return { workspace: pickWorkspace(workspaces.filter(isLocal), anyHost), source }
  } catch (error) {
    if (!(error instanceof CheckFailed) || error.problem.code !== 'workspace-not-found') throw error
    throw new CheckFailed('workspace-not-local', 'Pick a workspace on this computer', `Spillover is read from ${destination} over SSH, so the check's terminal opens on this computer. The workspace in the settings is not one here.`)
  }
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

/** Workspaces for the panel's picker, other machines first: Spillover's host is usually one. With
 *  an SSH destination only this computer's, where the terminal opens. */
export function workspaceChoices(workspaces: readonly Workspace[], overSsh = false): WorkspaceChoice[] {
  return workspaces
    .filter((w) => !overSsh || isLocal(w))
    .sort((a, b) => Number(isLocal(a)) - Number(isLocal(b)) || a.name.localeCompare(b.name))
    .slice(0, 500)
    .map((w) => ({
      id: w.id,
      label: [shownText(w.name), w.project && w.project !== w.name ? shownText(w.project) : '', isLocal(w) ? 'this computer' : shownText(w.hostId)]
        .filter(Boolean)
        .join(', ')
    }))
}

export type Checked = { reading: Reading; source: string }

export async function runCheck(host: Host, settings: CheckSettings, clock: Clock, signal: AbortSignal): Promise<Checked> {
  const path = quotePath(settings.spilloverPath || 'spillover')
  if (path === null) {
    throw new CheckFailed('bad-path', "The Spillover command can't be used", "Give a path without backslashes or a leading dash in the plugin's settings.")
  }
  const destination = settings.ssh === '' ? null : sshDestination(settings.ssh)
  if (settings.ssh !== '' && destination === null) {
    // Reading this computer instead would show the wrong machine's numbers.
    throw new CheckFailed(
      'bad-destination',
      "The SSH destination can't be used",
      'Give user@host or a host name from your ssh config, with letters, digits, dots, dashes and underscores only. Put a port or other options in your ssh config.'
    )
  }
  const { workspace, source } = target(await listWorkspaces(host), settings, destination)
  const nonce = randomBytes(8).toString('hex')
  const command = destination === null ? checkCommand(path, nonce) : sshCheckCommand(destination, path, nonce)
  let terminalId: string
  try {
    terminalId = (
      await host.call('terminal.create', { workspaceId: workspace.id, title: TITLE, command })
    ).terminalId
  } catch (error) {
    throw unreachable(error)
  }
  try {
    const answer = await waitForAnswer(host, terminalId, nonce, destination, clock, signal)
    return { reading: readSections(unpackOrFail(answer)), source }
  } finally {
    // If Orca refuses, the terminal ends by itself a minute after it answered.
    await host.call('terminal.close', { terminalId }).catch(() => undefined)
  }
}

async function waitForAnswer(
  host: Host,
  terminalId: string,
  nonce: string,
  destination: string | null,
  clock: Clock,
  signal: AbortSignal
): Promise<string> {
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
    const ended = destination === null ? null : findSshEnd(lines, nonce)
    if (ended) {
      const { code, title, detail } = sshProblem(ended, destination!, nonce)
      throw new CheckFailed(code, title, detail)
    }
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
