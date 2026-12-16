// One check of one computer: open a terminal on this computer with the command, wait for the answer
// and close the terminal. Orca lets a plugin type only into the focused workspace, so a terminal is
// opened per check instead of typing into an old one.
import { randomBytes } from 'node:crypto'
import type { OrcaWorkerApi } from 'orca/worker'
import { isHere, type Decision, type Listed, type Workspace } from './follow.ts'
import type { Reading, WorkspaceChoice } from './protocol.ts'
import { CheckFailed, readSections, shownText } from './reading.ts'
import { findSshEnd, sshCheckCommand, sshDestination, sshProblem } from './ssh.ts'
import { checkCommand, findAnswer, quotePath, unpack } from './terminal-answer.ts'

export type Host = Pick<OrcaWorkerApi['host'], 'call'>
export type CheckSettings = { workspace: string; spilloverPath: string }
/** The computer to read, from `decide`: over `ssh`, or this one when that is null. */
export type Target = Pick<Decision, 'ssh' | 'name'>
/** `sleep` ends early when the signal aborts. */
export type Clock = { now(): number; sleep(ms: number, signal: AbortSignal): Promise<void> }

const TITLE = 'Spillover check'
const GIVE_UP_AFTER_MS = 90_000
const MAX_LINES = 2000
const RETRYABLE = new Set(['rate_limited', 'timeout', 'unavailable'])

const failure = (error: unknown): { code: string; message: string; retryAfterMs?: number } =>
  error as { code: string; message: string; retryAfterMs?: number }

/** The terminal is always on this computer, so this is never the far machine's fault. */
function unreachable(error: unknown, { ssh, name }: Target): CheckFailed {
  const reason = shownText(String(failure(error)?.message ?? error), 200)
  return new CheckFailed(
    'unreachable',
    ssh === null ? "Couldn't use a terminal on this computer" : `Couldn't check ${name}`,
    `Orca could not use a terminal on this computer: ${reason}. Refresh to try again.`
  )
}

/** Two rows with one id leave it open on which computer a terminal would start. */
const hasOwnId = (w: Workspace, all: readonly Workspace[]) => all.filter(({ id }) => id === w.id).length === 1

/** The workspace on this computer that the setting names, by id first, then by path or name. The
 *  check's terminal opens there, over SSH too: this computer has the person's keys and config. */
export function pickWorkspace(workspaces: readonly Workspace[], setting: string): Workspace {
  const wanted = setting.trim()
  if (!wanted) {
    throw new CheckFailed('no-workspace', 'Pick a workspace', 'Choose any workspace on this computer. Each check opens a terminal there for a few seconds.')
  }
  const named = (['id', 'path', 'name'] as const).map((field) => workspaces.filter((w) => w[field] === wanted))
  for (const matches of named.map((rows) => rows.filter(isHere))) {
    if (matches.length === 1 && hasOwnId(matches[0]!, workspaces)) return matches[0]!
    if (matches.length) throw new CheckFailed('workspace-ambiguous', 'More than one workspace matches', 'Pick one below.')
  }
  if (named.some((rows) => rows.length)) {
    throw new CheckFailed('workspace-not-local', 'Pick a workspace on this computer', 'The check\'s terminal opens on this computer, and the workspace in the settings is not one here. To see another computer, set "Reach Spillover over SSH" in the plugin\'s settings.')
  }
  throw new CheckFailed('workspace-not-found', 'Workspace not found', 'Orca has no workspace like the one in the settings. It may have been removed. Pick another below.')
}

export async function listWorkspaces(host: Host): Promise<NonNullable<Listed>> {
  const { workspaces, truncated } = await host.call('workspace.list')
  return { workspaces, truncated }
}

/** This computer's workspaces, for the panel's picker. */
export function workspaceChoices(workspaces: readonly Workspace[]): WorkspaceChoice[] {
  return workspaces
    .filter((w) => isHere(w) && hasOwnId(w, workspaces))
    .sort((a, b) => a.name.localeCompare(b.name))
    .slice(0, 500)
    .map((w) => ({ id: w.id, label: [shownText(w.name), w.project && w.project !== w.name ? shownText(w.project) : ''].filter(Boolean).join(', ') }))
}

/** Reads the target once. It never reads another computer instead: it fails. */
export async function runCheck(host: Host, settings: CheckSettings, target: Target, listed: Listed, clock: Clock, signal: AbortSignal): Promise<Reading> {
  const path = quotePath(settings.spilloverPath || 'spillover')
  if (path === null) {
    throw new CheckFailed('bad-path', "The Spillover command can't be used", "Give a path without backslashes or a leading dash in the plugin's settings.")
  }
  const destination = target.ssh === null ? null : sshDestination(target.ssh)
  if (target.ssh !== null && destination === null) {
    throw new CheckFailed(
      'bad-destination',
      "The SSH destination can't be used",
      'Give user@host or a host name from your ssh config, with letters, digits, dots, dashes and underscores only. Put a port or other options in your ssh config.'
    )
  }
  if (listed === null) {
    throw new CheckFailed('unreachable', `Couldn't check ${target.name}`, 'Orca could not list its workspaces, and each check needs one on this computer for its terminal. The next try is in a minute.')
  }
  const workspace = pickWorkspace(listed.workspaces, settings.workspace)
  const nonce = randomBytes(8).toString('hex')
  const command = destination === null ? checkCommand(path, nonce) : sshCheckCommand(destination, path, nonce)
  let terminalId: string
  try {
    terminalId = (
      await host.call('terminal.create', { workspaceId: workspace.id, title: TITLE, command })
    ).terminalId
  } catch (error) {
    throw unreachable(error, target)
  }
  try {
    return readSections(unpackOrFail(await waitForAnswer(host, terminalId, nonce, target, destination, clock, signal)))
  } finally {
    // If Orca refuses, the terminal ends by itself a minute after it answered.
    await host.call('terminal.close', { terminalId }).catch(() => undefined)
  }
}

async function waitForAnswer(
  host: Host,
  terminalId: string,
  nonce: string,
  target: Target,
  destination: string | null,
  clock: Clock,
  signal: AbortSignal
): Promise<string> {
  const giveUpAt = clock.now() + GIVE_UP_AFTER_MS
  let wait = 1000
  while (clock.now() < giveUpAt && !signal.aborted) {
    await clock.sleep(wait, signal)
    if (signal.aborted) break
    wait = 1500
    let lines: readonly string[]
    try {
      lines = (await host.call('terminal.read', { terminalId, maxLines: MAX_LINES })).lines
    } catch (error) {
      if (!RETRYABLE.has(failure(error).code)) throw unreachable(error, target)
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
  throw new CheckFailed('timed-out', `No answer from ${target.name}`, 'The terminal opened, but Spillover did not answer within 90 seconds. Refresh to try again.')
}

const unreadable = () => new CheckFailed('unreadable', "Couldn't read the answer", 'The terminal returned something other than a complete answer. Refresh to try again.')

function unpackOrFail(payload: string) {
  try {
    return unpack(payload)
  } catch {
    throw unreadable()
  }
}
