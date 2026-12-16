// Turns Spillover's JSON answers into what the panel shows. It only checks shapes, shortens and
// picks fields: every number comes from Spillover.
import type {
  AccountLimits,
  ChatMove,
  Delegates,
  Gateway,
  LimitWindow,
  Moves,
  Part,
  Problem,
  Reading,
  Spend,
  Usage
} from './protocol.ts'
import type { Section } from './terminal-answer.ts'

export const NEEDS_VERSION = '0.1.29'
const USAGE_ERROR = 2

export class CheckFailed extends Error {
  readonly problem: Problem
  constructor(code: Problem['code'], title: string, detail: string) {
    super(title)
    this.problem = { code, title, detail }
  }
}

type Fields = Record<string, unknown>

const isFields = (value: unknown): value is Fields =>
  typeof value === 'object' && value !== null && !Array.isArray(value)
const fields = (value: unknown): Fields => {
  if (!isFields(value)) throw new Error('expected an object')
  return value
}
const rows = (value: unknown): Fields[] => {
  if (!Array.isArray(value)) throw new Error('expected a list')
  return value.map(fields)
}
const number = (value: unknown): number => {
  if (typeof value !== 'number' || !Number.isFinite(value)) throw new Error('expected a number')
  return value
}
const numberOrNull = (value: unknown): number | null =>
  typeof value === 'number' && Number.isFinite(value) ? value : null
const time = (value: unknown): number | null => {
  const at = typeof value === 'string' ? Date.parse(value) : NaN
  return Number.isNaN(at) ? null : at
}
const epochSeconds = (value: unknown): number | null => {
  const at = numberOrNull(value)
  return at === null ? null : at * 1000
}

/** Text as shown: one line, not too long. Spillover masks emails already; one that still shows up
 *  (in a bot's or a folder's name, say) is hidden here. */
export function shownText(value: unknown, max = 80): string {
  if (typeof value !== 'string') throw new Error('expected text')
  const line = value
    .replace(/[\p{Cc}\p{Cf}\s]+/gu, ' ')
    .replace(/[^\s@<>()]+@[^\s@<>()]+\.[^\s@<>()]+/g, (email) => (/^.\*{3}@/.test(email) ? email : '(email hidden)'))
    .trim()
  return line.length > max ? `${line.slice(0, max - 1)}…` : line
}
const textOrNull = (value: unknown, max?: number): string | null =>
  typeof value === 'string' && value ? shownText(value, max) : null
const lastPart = (path: unknown): string | null =>
  typeof path === 'string' ? textOrNull(path.split('/').filter(Boolean).pop() ?? '/') : null

function limits(json: unknown): AccountLimits[] {
  return rows(fields(json).accounts).map((row) => ({
    name: shownText(fields(row.account).name),
    current: row.isDefault === true,
    readAt: time(row.capturedAt),
    outOfRoom: row.outOfRoom === true,
    runningChats: numberOrNull(row.runningChats) ?? 0,
    windows: rows(row.windows).map(
      (w): LimitWindow => ({
        kind: shownText(w.kind),
        usedPercent: number(w.usedPercent),
        leftPercent: number(w.leftPercent),
        resetsAt: time(w.resetsAt),
        outlook: textOrNull(w.outlook),
        runsOutAt: time(w.runsOutAt),
        projectedAtReset: numberOrNull(w.projectedAtReset),
        capPercent: numberOrNull(w.capPercent),
        capReached: w.capReached === true
      })
    )
  }))
}

function usage(json: unknown): Usage {
  const all = fields(json)
  return {
    days: number(all.days),
    accounts: rows(all.accounts).map((row) => ({
      name: shownText(fields(row.account).name),
      tokens: number(row.tokens),
      messages: number(row.messages)
    })),
    bots: rows(all.bots).map((row) => ({
      name: shownText(row.bot),
      tokens: number(row.tokens),
      account: isFields(row.account) ? textOrNull(row.account.name) : null
    }))
  }
}

/** Account names by the ids Spillover shows, so a move can name its accounts. */
function accountNames(...answers: unknown[]): Map<string, string> {
  const names = new Map<string, string>()
  for (const answer of answers) {
    const accounts = isFields(answer) && Array.isArray(answer.accounts) ? answer.accounts : []
    for (const row of accounts) {
      const account = isFields(row) && isFields(row.account) ? row.account : {}
      if (typeof account.id === 'string' && typeof account.name === 'string') {
        names.set(account.id, shownText(account.name))
      }
    }
  }
  return names
}

function moves(json: unknown, names: Map<string, string>): Moves {
  const all = fields(json)
  const account = (id: unknown) => (typeof id === 'string' ? (names.get(id) ?? textOrNull(id)) : null)
  return {
    events: rows(all.events).map((row): ChatMove => {
      const at = time(row.at)
      if (at === null) throw new Error('expected a time')
      return {
        at,
        kind: shownText(row.kind),
        folder: lastPart(row.folder),
        from: account(row.from),
        to: account(row.to),
        outcome: textOrNull(row.outcome)
      }
    }),
    more: all.more === true
  }
}

function delegates(json: unknown): Delegates {
  const all = fields(json)
  const spend = (value: unknown): Spend => {
    const part = fields(value)
    return { calls: number(part.calls), failures: number(part.failures), tokens: number(part.tokensOffClaude) }
  }
  return {
    since: shownText(all.since),
    nightStart: shownText(all.nightStart),
    nightEnd: shownText(all.nightEnd),
    day: spend(all.day),
    night: spend(all.night),
    models: rows(all.byModel).map((row) => ({
      name: shownText(row.model),
      day: spend(row.day).tokens,
      night: spend(row.night).tokens
    }))
  }
}

function gateway(json: unknown): Gateway {
  const all = fields(json)
  if (typeof all.answering !== 'boolean' || typeof all.running !== 'boolean') throw new Error('expected a state')
  const restart = isFields(all.lastRestart) ? all.lastRestart : {}
  return {
    state: all.answering ? 'up' : all.running ? 'silent' : all.installed === false ? 'missing' : 'down',
    startedAt: epochSeconds(all.startedAt),
    restarts: numberOrNull(all.restarts) ?? 0,
    lastRestartAt: epochSeconds(restart.at),
    lastRestartReason: textOrNull(restart.reason, 160),
    service: textOrNull(all.service)
  }
}

function parsed(section: Section | undefined): unknown {
  if (!section || section.exit !== 0) return undefined
  try {
    return JSON.parse(section.body)
  } catch {
    return undefined
  }
}

function part<T>(section: Section | undefined, command: string, read: (json: unknown) => T): Part<T> {
  if (section?.exit === USAGE_ERROR) {
    return { ok: false, why: `The Spillover on that machine does not have "spillover ${command}". Update it.` }
  }
  if (section && section.exit !== 0) {
    return { ok: false, why: `Spillover could not answer (exit ${section.exit}). Run "spillover ${command}" on that machine to see why.` }
  }
  try {
    return { ok: true, value: read(parsed(section)) }
  } catch {
    return { ok: false, why: `Spillover's answer to "spillover ${command}" is not one this panel knows. Update the plugin and Spillover to the same version.` }
  }
}

/** The reading in an unpacked answer. Throws `CheckFailed` when there is nothing to show. */
export function readSections(sections: Map<string, Section>): Reading {
  const version = sections.get('version')
  if (!version) {
    throw new CheckFailed('unreadable', "Couldn't read the answer", 'The check ran, but its answer is incomplete. Refresh to try again.')
  }
  if (version.exit === 127 || version.exit === 126) {
    throw new CheckFailed(
      'missing',
      'Spillover not found on that machine',
      'Install Spillover there, or set its full path under "Spillover command" in the plugin\'s settings. A command run over SSH may not find what a terminal there does.'
    )
  }
  const tools = ['usage', 'limit_forecast', 'moves_timeline', 'delegate_spend'].map((name) => sections.get(name))
  const found = /^\d+\.\d+\.\d+[\w.+-]*$/.test(version.body) ? version.body : null
  // Decided by what it can do: a build between releases has the version of the release before it.
  if (tools.every((tool) => tool?.exit === USAGE_ERROR)) {
    throw new CheckFailed(
      'too-old',
      'Spillover is too old on that machine',
      sections.get('server')?.exit === 0
        ? `Its mcp-server does not offer what this panel reads${found ? ` (it says it is ${found})` : ''}. Update Spillover there.`
        : `It has no mcp-server command, which this panel reads from${found ? ` (it says it is ${found})` : ''}. Update it to ${NEEDS_VERSION} or newer.`
    )
  }
  const [usageAnswer, limitsAnswer, movesAnswer, spendAnswer] = tools
  const names = accountNames(parsed(limitsAnswer), parsed(usageAnswer))
  const reading: Reading = {
    version: found,
    limits: part(limitsAnswer, 'mcp-server call limit_forecast', limits),
    usage: part(usageAnswer, 'mcp-server call usage', usage),
    moves: part(movesAnswer, 'mcp-server call moves_timeline', (json) => moves(json, names)),
    delegates: part(spendAnswer, 'mcp-server call delegate_spend', delegates),
    gateway: part(sections.get('gateway'), 'delegate gateway status --json', gateway)
  }
  const parts = [reading.limits, reading.usage, reading.moves, reading.delegates]
  if (!parts.some((p) => p.ok) && tools.every((tool) => tool && tool.exit !== 0)) {
    throw new CheckFailed(
      'server-failed',
      'Spillover answers with errors',
      'Its mcp-server is there, but every question failed. Run "spillover mcp-server call usage" on that machine to see why.'
    )
  }
  if (![...parts, reading.gateway].some((p) => p.ok)) {
    throw new CheckFailed('unreadable', "Couldn't read Spillover's answer", 'None of its answers are ones this panel knows. Update the plugin and Spillover to the same version.')
  }
  return reading
}
