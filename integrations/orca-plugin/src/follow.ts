// Which computer the panel, the status bar item and the commands show. The only place that decides.
//
// Orca names the focused workspace but not its computer. Its workspace list has a host for each
// row, without the workspaces of a Remote Orca Server. So the list can prove that the focused
// workspace is on this computer, and nothing else: in every other case the person's pick is shown.
import type { Computer } from './protocol.ts'
import { shownText } from './reading.ts'
import { sshDestination } from './ssh.ts'

/** What Orca said about the focus. `unread` until it answered. */
export type Focus = { kind: 'workspace'; id: string | null } | { kind: 'none' } | { kind: 'unread' }

export type Workspace = { id: string; name: string; path: string; project?: string | null; hostId: string | null }
/** Orca's workspace list, or null when it could not be read. */
export type Listed = { workspaces: readonly Workspace[]; truncated: boolean } | null

export type Decision = Computer & {
  /** The SSH setting to read over, unchecked; null reads this computer. */
  ssh: string | null
}

const HERE = 'this computer'

export const focusOf = (context: { workspaceId?: string } | null): Focus =>
  context === null ? { kind: 'none' } : { kind: 'workspace', id: context.workspaceId ?? null }

export const sameFocus = (a: Focus, b: Focus): boolean =>
  a.kind === b.kind && (a.kind !== 'workspace' || b.kind !== 'workspace' || a.id === b.id)

/** A row without a host is not counted: Orca doesn't say where it is. */
export const isHere = (w: Workspace): boolean => w.hostId === 'local'

function place(focus: Focus, listed: Listed): { here: boolean; why: string } {
  const unknown = (why: string) => ({ here: false, why })
  if (focus.kind === 'none') return unknown('Orca reports no focused workspace.')
  if (focus.kind === 'unread' || focus.id === null) return unknown("Orca didn't say which workspace is focused.")
  if (listed === null) return unknown("Orca couldn't list its workspaces, so it is unknown where the focused one is.")
  if (listed.truncated) return unknown("Orca's workspace list is cut short, so it is unknown where the focused one is.")
  const rows = listed.workspaces.filter((w) => w.id === focus.id)
  if (rows.length === 0) return unknown("The focused workspace is not in Orca's list, so it is unknown where it is.")
  if (rows.length > 1) return unknown('More than one workspace has the id of the focused one, so it is unknown where it is.')
  if (isHere(rows[0]!)) return { here: true, why: 'The focused workspace is on it.' }
  return unknown(
    rows[0]!.hostId === null
      ? "Orca doesn't record where the focused workspace is."
      : `Orca lists the focused workspace on ${shownText(rows[0]!.hostId)}.`
  )
}

export function decide(focus: Focus, listed: Listed, sshSetting: string): Decision {
  const { here, why } = place(focus, listed)
  const pick = sshSetting.trim()
  if (here) return { ssh: null, name: HERE, picked: false, why }
  if (!pick) return { ssh: null, name: HERE, picked: false, why: `${why} No other computer is picked in the plugin's settings.` }
  // A usable destination has only plain characters; `shownText` would take user@host.example for an email.
  return { ssh: pick, name: sshDestination(pick) ?? shownText(pick), picked: true, why }
}
