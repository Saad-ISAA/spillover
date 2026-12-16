// The one command a check runs, and finding its answer in what the terminal shows.
//
// The answer travels as gzip in base64 between two markers. Wrapping, trailing spaces and colour
// codes cannot change it once white space is dropped, gzip's checksum catches anything else, and
// nothing readable stays on screen. The markers hold a number made for this check, and the typed
// command never contains them whole, so its echo is not mistaken for the answer.
import { gunzipSync } from 'node:zlib'

const READ_TOOLS = ['usage', 'limit_forecast', 'moves_timeline', 'delegate_spend']
export const TAG = 'SPILLOVER'
const MAX_ANSWER_BYTES = 8 * 1024 * 1024

/** How long the terminal stays after answering. It then ends by itself if nobody closed it. */
export const LINGER_SECONDS = 60

/** Where a command over SSH also looks: its PATH is often shorter than a terminal's. */
export const FAR_PATH = 'PATH="$PATH:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"'

/** Runs under `sh` with the Spillover path, the tag and the nonce. It holds no single quote, so it
 *  can sit between two. `mcp-server status` only tells whether this Spillover has that command. */
export const readScript = [
  's=$1; m="$2:$3"',
  'r() { printf "\\n@@ %s\\n" "$1"; shift; "$@"; printf "\\n@@ exit %s\\n" $?; }',
  'printf "\\n<<%s:BEGIN>>\\n" "$m"',
  `{ r version "$s" version; r server "$s" mcp-server status; for t in ${READ_TOOLS.join(' ')}; do r $t "$s" mcp-server call $t; done; ` +
    'r gateway "$s" delegate gateway status --json; } 2>/dev/null | gzip -c | base64 | fold -w 76',
  'printf "\\n<<%s:END>>\\n" "$m"'
].join('; ')

/** One word in every shell (sh, bash, zsh, fish), also when quoted again. A quote becomes `"'"`
 *  and not `\'`, which fish reads differently inside a second pair of quotes. */
export const quote = (text: string): string => `'${text.replaceAll("'", `'"'"'`)}'`

/** The path as one shell word, or null for a path that cannot be quoted the same in every shell. */
export function quotePath(path: string): string | null {
  const trimmed = path.trim()
  if (!trimmed || trimmed.startsWith('-') || /[\\\u0000-\u001f\u007f]/.test(trimmed)) return null
  return trimmed.startsWith('~/') ? `"$HOME"${quote(trimmed.slice(1))}` : quote(trimmed)
}

/** The command for one check. `quotedPath` comes from `quotePath`; `nonce` is letters and digits.
 *  The space in front keeps it out of the history of shells that skip such lines. */
export function checkCommand(quotedPath: string, nonce: string): string {
  return ` exec sh -c '${readScript}; sleep ${LINGER_SECONDS}' sh ${quotedPath} ${TAG} ${nonce}`
}

/** Terminal lines as one string without escape codes, control characters or white space. */
export function squash(lines: readonly string[]): string {
  return lines
    .join('\n')
    .replace(/\u001b\][^\u0007\u001b]*(?:\u0007|\u001b\\)/g, '')
    .replace(/\u001b\[[0-?]*[ -/]*[@-~]/g, '')
    .replace(/\u001b[ -/]*[0-~]/g, '')
    .replace(/[^!-~]+/g, '')
}

/** The base64 between this check's markers; `waiting` until the end marker shows. */
export function findAnswer(
  lines: readonly string[],
  nonce: string
): { state: 'waiting' } | { state: 'cut' } | { state: 'found'; payload: string } {
  const text = squash(lines)
  const begin = `<<${TAG}:${nonce}:BEGIN>>`
  const end = text.lastIndexOf(`<<${TAG}:${nonce}:END>>`)
  if (end < 0) return { state: 'waiting' }
  const start = text.lastIndexOf(begin, end)
  if (start < 0) return { state: 'cut' }
  return { state: 'found', payload: text.slice(start + begin.length, end) }
}

export type Section = { exit: number; body: string }

/** The sections of an answer by name. Throws when the answer is damaged. */
export function unpack(payload: string): Map<string, Section> {
  if (!payload || payload.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(payload)) {
    throw new Error('the answer is not base64')
  }
  const text = gunzipSync(Buffer.from(payload, 'base64'), { maxOutputLength: MAX_ANSWER_BYTES }).toString('utf8')
  const sections = new Map<string, Section>()
  for (const [, name, body, exit] of text.matchAll(/^@@ (\w+)\n([\s\S]*?)\n@@ exit (\d+)$/gm)) {
    sections.set(name!, { exit: Number(exit), body: body!.trim() })
  }
  return sections
}
