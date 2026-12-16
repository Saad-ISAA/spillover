// Words for what the worker read. Pure, so the panel and the status bar only place text.
import type { AccountLimits, ChatMove, Gateway, LimitWindow, PanelState, Spend } from './protocol.ts'

export type Tone = 'neutral' | 'accent' | 'success' | 'warning' | 'danger'

const WINDOW_NAMES: Record<string, string> = {
  five_hour: '5-hour',
  seven_day: 'Weekly',
  seven_day_opus: 'Weekly, Opus',
  seven_day_sonnet: 'Weekly, Sonnet'
}
export const windowName = (kind: string): string => WINDOW_NAMES[kind] ?? kind.replaceAll('_', ' ')

export function tokens(count: number): string {
  for (const [size, unit] of [[1e9, 'B'], [1e6, 'M'], [1e3, 'K']] as const) {
    if (count >= size) {
      const scaled = count / size
      return `${scaled >= 100 ? Math.round(scaled) : Number(scaled.toFixed(1))}${unit}`
    }
  }
  return String(count)
}

export const percent = (value: number): string => `${Math.round(value)}%`

/** A time as a person reads it: only the clock today, with the day otherwise. */
export function clock(at: number, now: number, locale?: string, timeZone?: string): string {
  const day = (ms: number) => new Intl.DateTimeFormat('en-CA', { dateStyle: 'short', timeZone }).format(ms)
  return new Intl.DateTimeFormat(locale, {
    ...(day(at) === day(now) ? {} : { weekday: 'short', day: 'numeric', month: 'short' }),
    hour: 'numeric',
    minute: '2-digit',
    timeZone
  }).format(at)
}

/** The window ended after Spillover last read it, so its numbers are from before the reset. */
export const hasReset = (window: LimitWindow, now: number): boolean => window.resetsAt !== null && window.resetsAt <= now

export function windowLine(window: LimitWindow, now: number, locale?: string, timeZone?: string): string {
  if (hasReset(window, now)) return 'Reset since the last reading'
  const at = (ms: number) => clock(ms, now, locale, timeZone)
  const resets = window.resetsAt === null ? '' : `resets ${at(window.resetsAt)}`
  const cap = window.capPercent === null ? '' : `${window.capReached ? 'your cap of' : 'cap'} ${percent(window.capPercent)}${window.capReached ? ' reached' : ''}`
  const outlook =
    window.outlook === 'runsOut' && window.runsOutAt !== null
      ? `runs out ${at(window.runsOutAt)} at this rate`
      : window.outlook === 'lastsUntilReset'
        ? `lasts until the reset${window.projectedAtReset === null ? '' : ` (${percent(window.projectedAtReset)} used by then)`}`
        : window.outlook === 'full'
          ? 'limit reached'
          : window.outlook === 'tooEarly'
            ? 'too early to forecast'
            : window.outlook === 'idle'
              ? 'not used yet'
              : ''
  const line = [outlook, resets, cap].filter(Boolean).join(', ')
  return line ? line[0]!.toUpperCase() + line.slice(1) : ''
}

export function windowTone(window: LimitWindow, now: number): Tone {
  if (hasReset(window, now)) return 'neutral'
  if (window.capReached || window.outlook === 'full' || window.leftPercent <= 0) return 'danger'
  return window.outlook === 'runsOut' ? 'warning' : 'neutral'
}

/** The account's window with the least left, leaving out windows that reset since. */
export function tightest(account: AccountLimits, now: number): LimitWindow | null {
  return account.windows
    .filter((window) => !hasReset(window, now))
    .reduce<LimitWindow | null>((least, window) => (least === null || window.leftPercent < least.leftPercent ? window : least), null)
}

export function moveLine(move: ChatMove): string {
  const from = move.from ?? 'an account'
  const to = move.to ?? 'another account'
  switch (move.kind) {
    case 'move':
      return `Moved from ${from} to ${to}`
    case 'moveToOrca':
      return `Moved from Herdr into Orca${move.outcome ? ` (${move.outcome})` : ''}`
    case 'limitStop':
      return move.outcome === 'cap' ? `Stopped at the cap on ${from}` : `Stopped at the limit on ${from}`
    case 'resume':
      return `${from === to ? `Resumed on ${to}` : `Resumed from ${from} on ${to}`}${move.outcome ? ` (${move.outcome})` : ''}`
    case 'capRefused':
      return `Not started: ${to} is at its cap`
    default:
      return move.kind
  }
}

export const spendLine = (spend: Spend): string =>
  `${spend.calls.toLocaleString('en-US')} calls${spend.failures ? `, ${spend.failures.toLocaleString('en-US')} failed` : ''}`

export function duration(ms: number): string {
  const minutes = Math.max(0, Math.floor(ms / 60_000))
  if (minutes < 1) return 'under a minute'
  if (minutes < 60) return `${minutes} min`
  const hours = Math.floor(minutes / 60)
  return hours < 48 ? `${hours} h ${minutes % 60} min` : `${Math.floor(hours / 24)} days`
}

const GATEWAY: Record<Gateway['state'], { label: string; short: string; tone: Tone }> = {
  up: { label: 'Up', short: 'gateway up', tone: 'success' },
  silent: { label: 'Running, not answering', short: 'gateway not answering', tone: 'danger' },
  down: { label: 'Down', short: 'gateway down', tone: 'danger' },
  missing: { label: 'Not set up', short: 'no gateway', tone: 'neutral' }
}
export const gatewayState = (gateway: Gateway) => GATEWAY[gateway.state]

export type StatusItem = { text: string; tone: Tone; tooltip: string }

/** Whose numbers these are, and why that computer. The panel and the commands both say it. */
export function sourceLine({ computer, reading, problem }: PanelState): string {
  if (!computer) return 'Working out which computer to show.'
  const lead = reading ? 'Numbers from' : problem ? 'No numbers from' : 'Reading'
  return `${lead} ${computer.name}${computer.picked ? ', your pick' : ''}. ${computer.why}`
}

/** What the refresh command answers. */
export function summary(state: PanelState, now: number, locale?: string, timeZone?: string): string {
  const { problem } = state
  return `${sourceLine(state)} ${problem ? `${problem.title}. ${problem.detail}` : statusItem(state, now, locale, timeZone).text}`
}

// Orca refuses a longer text or tooltip, and would go on showing the old one.
const TEXT_MAX = 64
const TOOLTIP_MAX = 256
const clip = (text: string, max: number) => (text.length > max ? `${text.slice(0, max - 1)}…` : text)
/** Keeps both ends: hosts often differ only in one of them. */
const short = (name: string) => (name.length > 24 ? `${name.slice(0, 12)}…${name.slice(-11)}` : name)
const capital = (text: string) => text[0]!.toUpperCase() + text.slice(1)

export function statusItem(state: PanelState, now: number, locale?: string, timeZone?: string): StatusItem {
  const item = statusParts(state, now, locale, timeZone)
  const { computer } = state
  if (!computer) return { ...item, text: `Spillover: ${item.text}` }
  const name = computer.picked ? short(computer.name) : capital(computer.name)
  return {
    tone: item.tone,
    text: clip(`${name}: ${item.text}`, TEXT_MAX),
    tooltip: clip(`${sourceLine({ ...state, computer: { ...computer, name: clip(computer.name, 100) } })} ${item.tooltip}`, TOOLTIP_MAX)
  }
}

/** The status bar item without its computer: the account new chats start on, its tightest limit and the gateway. */
function statusParts(state: PanelState, now: number, locale?: string, timeZone?: string): StatusItem {
  const { problem, reading, lastGoodAt } = state
  if (problem) {
    const last = lastGoodAt === null ? 'Not read since Orca started' : `Last read ${clock(lastGoodAt, now, locale, timeZone)}`
    return {
      text: problem.code === 'no-workspace' ? 'set up Spillover' : 'no data',
      tone: problem.code === 'no-workspace' ? 'neutral' : 'warning',
      tooltip: `${problem.title}. ${last}.`
    }
  }
  if (!reading) return { text: 'checking', tone: 'neutral', tooltip: lastGoodAt === null ? 'Not read since Orca started.' : `Last read ${clock(lastGoodAt, now, locale, timeZone)}.` }
  const account = reading.limits.ok ? (reading.limits.value.find((a) => a.current) ?? null) : null
  const window = account && tightest(account, now)
  const gateway = reading.gateway.ok ? gatewayState(reading.gateway.value) : null
  const left = !account ? 'limits unknown' : `${account.name} ${window ? `${percent(window.leftPercent)} left` : 'limit unknown'}`
  const tone: Tone = account?.outOfRoom || (window && windowTone(window, now) === 'danger')
    ? 'danger'
    : gateway?.tone === 'danger' || (window && windowTone(window, now) === 'warning')
      ? 'warning'
      : 'neutral'
  return {
    text: [left, gateway?.short ?? 'gateway unknown'].join(' · '),
    tone,
    tooltip: [
      window ? `${windowName(window.kind)} limit: ${windowLine(window, now, locale, timeZone)}` : 'Spillover',
      lastGoodAt === null ? '' : `Read ${clock(lastGoodAt, now, locale, timeZone)}`
    ]
      .filter(Boolean)
      .join('. ')
  }
}
