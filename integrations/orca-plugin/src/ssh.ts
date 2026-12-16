// Reaching Spillover on another machine over the person's own ssh: which destinations are allowed,
// the command the local terminal runs, and what ssh's failures mean.
//
// The ssh command only ever tightens the person's ssh config: it never prompts, forwards nothing
// and leaves host key checking as it is. Two shells read the script, the one in the local terminal
// and the login shell on the far side, so it is quoted once for each and runs under `sh` there.
import type { Problem } from './protocol.ts'
import { FAR_PATH, LINGER_SECONDS, quote, readScript, squash, TAG } from './terminal-answer.ts'

const NAME = '[A-Za-z0-9_][A-Za-z0-9._-]*'
const DESTINATION = new RegExp(`^(?:${NAME}@)?${NAME}$`)

/** The destination, or null for anything but `host` or `user@host` in plain characters. */
export function sshDestination(setting: string): string | null {
  const destination = setting.trim()
  return destination.length <= 255 && DESTINATION.test(destination) ? destination : null
}

// LogLevel hides the server's banner but keeps errors. ControlMaster=no uses a shared connection
// the person has open, and never leaves one behind. ServerAliveInterval ends a dead connection.
const OPTIONS = [
  '-a -T -x',
  ...['BatchMode=yes', 'ConnectTimeout=10', 'ServerAliveInterval=10', 'ClearAllForwardings=yes', 'ControlMaster=no', 'LogLevel=ERROR'].map((o) => `-o ${o}`)
].join(' ')

const LOCAL_SCRIPT = [
  'm="$1:$2"; e=none',
  'printf "\\n<<%s:SSH>>\\n" "$m"',
  `command -v ssh >/dev/null && { ssh ${OPTIONS} -- "$3" "$4" </dev/null; e=$?; }`,
  'printf "\\n<<%s:SSH:%s>>\\n" "$m" "$e"',
  `sleep ${LINGER_SECONDS}`
].join('; ')

/** The command for one check over SSH. `destination` comes from `sshDestination`, `quotedPath`
 *  from `quotePath`: `~` in it is the home folder on the far side. */
export function sshCheckCommand(destination: string, quotedPath: string, nonce: string): string {
  const remote = `sh -c '${FAR_PATH}; ${readScript}' sh ${quotedPath} ${TAG} ${nonce}`
  return ` exec sh -c '${LOCAL_SCRIPT}' sh ${TAG} ${nonce} ${quote(destination)} ${quote(remote)}`
}

/** How ssh ended, with what the terminal showed while it ran; null while it runs. */
export function findSshEnd(lines: readonly string[], nonce: string): { exit: number | null; text: string } | null {
  const text = squash(lines)
  const end = text.match(new RegExp(`<<${TAG}:${nonce}:SSH:(\\d+|none)>>`))
  if (!end) return null
  const start = `<<${TAG}:${nonce}:SSH>>`
  const from = text.lastIndexOf(start, end.index)
  return {
    exit: end[1] === 'none' ? null : Number(end[1]),
    text: text.slice(from < 0 ? 0 : from + start.length, end.index)
  }
}

const SSH_FAILED = 255
const TRY = (destination: string) => `Run "ssh ${destination}" in a terminal on this computer`

/** Why ssh ended without an answer. Never quotes what ssh or the machine printed.
 *  `text` has no white space (see `squash`), so the patterns have none either. */
export function sshProblem(end: { exit: number | null; text: string }, destination: string, nonce: string): Problem {
  const { exit, text } = end
  if (exit === null) {
    return { code: 'ssh-missing', title: 'ssh not found on this computer', detail: 'A new terminal here doesn\'t find the ssh command. Install it or fix the PATH.' }
  }
  if (exit !== SSH_FAILED) {
    return {
      code: 'ssh-failed',
      title: `The check didn't run on ${destination}`,
      detail: `SSH connected, but the command ended early (exit ${exit}). That login may not be allowed to run commands.`
    }
  }
  const says = (pattern: RegExp) => pattern.test(text)
  // The answer had started, so signing in worked.
  if (text.includes(`<<${TAG}:${nonce}:BEGIN>>`)) return dropped(destination)
  if (says(/HOSTIDENTIFICATIONHASCHANGED|Hostkeyfor\S+haschanged|REVOKEDHOSTKEY/i)) {
    return {
      code: 'ssh-host-key-changed',
      title: `The host key of ${destination} has changed`,
      detail: 'It is not the key this computer trusts. The machine may have been reinstalled, or someone may be intercepting the connection. Confirm the new key with whoever runs the machine before you trust it. Nothing was sent.'
    }
  }
  if (says(/Hostkeyverificationfailed|hostkeyisknownfor/i)) {
    return {
      code: 'ssh-host-key-unknown',
      title: `This computer doesn't know ${destination} yet`,
      detail: `${TRY(destination)} once, compare the key it shows with the machine's own, and accept it. Then refresh.`
    }
  }
  if (says(/Permissiondenied\(|Toomanyauthenticationfailures|Nosupportedauthenticationmethods/i)) {
    return {
      code: 'ssh-auth',
      title: `${destination} refused the sign-in`,
      detail: `The check never asks for a password or passphrase, so it needs a key that works without one, such as one in your ssh agent. ${TRY(destination)}: it must connect without asking.`
    }
  }
  if (says(/Couldnotresolvehostname/i)) {
    return { code: 'ssh-unreachable', title: `No machine found for ${destination}`, detail: 'Its name could not be looked up. Check the spelling, your network and your VPN.' }
  }
  if (says(/connecttohost\S+port|bannerexchange|kex_exchange_identification|(?:Connection|Operation)timedout|Connectionrefused/i)) {
    return { code: 'ssh-unreachable', title: `Couldn't reach ${destination}`, detail: 'It did not answer on its SSH port. Check that it is on, that SSH is running there, and your network or VPN.' }
  }
  if (says(/Connection(?:to\S+)?closed|Connectionreset|client_loop|Brokenpipe|notresponding/i)) return dropped(destination)
  return { code: 'ssh-failed', title: `SSH to ${destination} failed`, detail: `${TRY(destination)} to see why.` }
}

const dropped = (destination: string): Problem => ({
  code: 'ssh-dropped',
  title: `The connection to ${destination} dropped`,
  detail: 'It ended before the answer was complete. Refresh to try again.'
})
