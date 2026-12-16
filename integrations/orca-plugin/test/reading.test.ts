import assert from 'node:assert/strict'
import { describe, test } from 'node:test'
import { CheckFailed, readSections, shownText } from '../src/reading.ts'
import { unpack } from '../src/terminal-answer.ts'
import { fixture, payload, TOOLS, type Sections } from './answers.ts'

const reading = (changes: Sections = {}) => readSections(unpack(payload(changes)))
const value = <T>(part: { ok: true; value: T } | { ok: false; why: string }): T => {
  assert.ok(part.ok, part.ok ? '' : part.why)
  return part.value
}
const problem = (changes: Sections) => {
  try {
    reading(changes)
  } catch (error) {
    assert.ok(error instanceof CheckFailed)
    return error.problem
  }
  return assert.fail('expected the check to fail')
}

describe('a full answer', () => {
  const full = reading()

  test('limits', () => {
    const [current, other] = value(full.limits)
    assert.equal(current!.name, 'Default')
    assert.equal(current!.current, true)
    assert.equal(current!.readAt, Date.parse('2027-03-01T09:55:00Z'))
    assert.deepEqual(current!.windows.map((w) => [w.kind, w.leftPercent, w.outlook, w.capPercent]), [
      ['five_hour', 70.4, 'lastsUntilReset', null],
      ['seven_day', 22, 'runsOut', 80]
    ])
    assert.equal(other!.readAt, null)
    assert.equal(other!.outOfRoom, true)
  })

  test('usage per bot and account', () => {
    const usage = value(full.usage)
    assert.deepEqual(usage.accounts[0], { name: 'Default', tokens: 1234567890, messages: 5400 })
    assert.deepEqual(usage.bots, [
      { name: 'Garden Bot', tokens: 4200000, account: 'j***@example.com' },
      { name: 'Idle Bot', tokens: 0, account: null }
    ])
  })

  test('moves name their accounts and only the folder itself', () => {
    const { events, more } = value(full.moves)
    assert.equal(more, true)
    assert.deepEqual(events[0], {
      at: Date.parse('2027-03-01T09:30:00Z'), kind: 'resume', folder: 'greenhouse', from: 'j***@example.com', to: 'Default', outcome: 'resumed'
    })
    assert.equal(events[2]!.to, 'acct-ffffffffffff')
    assert.equal(events[3]!.from, null)
  })

  test('delegates, day and night', () => {
    const spend = value(full.delegates)
    assert.deepEqual(spend.day, { calls: 10, failures: 1, tokens: 1500000 })
    assert.deepEqual(spend.night, { calls: 1400, failures: 0, tokens: 250000 })
    assert.deepEqual(spend.models[1], { name: 'night-model', day: 0, night: 250000 })
  })

  test('gateway', () => {
    const gateway = value(full.gateway)
    assert.equal(gateway.state, 'up')
    assert.equal(gateway.startedAt, 1803891001500)
    assert.equal(gateway.lastRestartReason, 'the gateway ended: killed by SIGKILL (exit code 137)')
  })
})

test('empty data reads as empty, not as an error', () => {
  const none = JSON.stringify({ calls: 0, failures: 0, inputTokens: 0, outputTokens: 0, tokensOffClaude: 0 })
  const empty = reading({
    usage: { body: '{"accounts":[],"bots":[],"days":7,"note":""}' },
    limit_forecast: { body: '{"accounts":[],"method":""}' },
    moves_timeline: { body: '{"events":[],"more":false}' },
    delegate_spend: { body: `{"byModel":[],"day":${none},"night":${none},"nightStart":"20:00","nightEnd":"06:00","since":"2027-02-22","note":""}` },
    gateway: { body: '{"answering":false,"installed":false,"port":0,"restarts":0,"running":false}' }
  })
  assert.deepEqual(value(empty.limits), [])
  assert.deepEqual(value(empty.usage), { days: 7, accounts: [], bots: [] })
  assert.deepEqual(value(empty.moves), { events: [], more: false })
  assert.equal(value(empty.delegates).day.calls, 0)
  assert.deepEqual(value(empty.gateway), {
    state: 'missing', startedAt: null, restarts: 0, lastRestartAt: null, lastRestartReason: null, service: null
  })
})

test('a gateway that is down, or runs without answering', () => {
  const state = (body: string) => value(reading({ gateway: { body } }).gateway).state
  assert.equal(state('{"answering":false,"installed":true,"port":34200,"restarts":3,"running":false}'), 'down')
  assert.equal(state('{"answering":false,"installed":true,"port":34200,"restarts":3,"running":true}'), 'silent')
})

describe('what goes wrong', () => {
  test('one failed answer leaves the others', () => {
    const part = reading({ usage: { exit: 1 }, moves_timeline: { body: 'oops' }, delegate_spend: { body: '{"day":{}}' } })
    assert.match(part.usage.ok ? '' : part.usage.why, /exit 1.*mcp-server call usage|mcp-server call usage/)
    assert.equal(part.moves.ok, false)
    assert.equal(part.delegates.ok, false)
    assert.equal(part.limits.ok, true)
  })

  test('a Spillover without mcp-server', () => {
    const old = Object.fromEntries(['server', ...TOOLS].map((name) => [name, { exit: 2 }]))
    const p = problem({ ...old, version: { body: '0.1.28' }, gateway: { body: 'UP :34200' } })
    assert.equal(p.code, 'too-old')
    assert.match(p.detail, /no mcp-server command.*it says it is 0\.1\.28.*0\.1\.29 or newer/)
  })

  test('the version number alone never makes it too old', () => {
    assert.equal(reading({ version: { body: '0.1.28' } }).usage.ok, true)
    assert.equal(reading({ version: { body: 'dev build' } }).version, null)
  })

  test('an mcp-server without the tools the panel reads', () => {
    const p = problem(Object.fromEntries(TOOLS.map((tool) => [tool, { exit: 2 }])))
    assert.equal(p.code, 'too-old')
    assert.match(p.detail, /does not offer/)
    const one = reading({ moves_timeline: { exit: 2 } })
    assert.match(one.moves.ok ? '' : one.moves.why, /does not have "spillover mcp-server call moves_timeline"/)
  })

  test('an mcp-server that only answers with errors is not called old', () => {
    const p = problem({ ...Object.fromEntries(TOOLS.map((tool) => [tool, { exit: 1 }])), version: { body: '0.1.28' } })
    assert.equal(p.code, 'server-failed')
  })

  test('no Spillover', () => {
    assert.equal(problem({ version: { exit: 127 } }).code, 'missing')
    assert.equal(problem({ version: { exit: 126 } }).code, 'missing')
  })

  test('nothing readable', () => {
    assert.equal(problem({ version: null }).code, 'unreadable')
    const broken = Object.fromEntries([...TOOLS, 'gateway'].map((name) => [name, { body: '[]' }]))
    assert.equal(problem(broken).code, 'unreadable')
  })
})

describe('shown text', () => {
  test('hides a whole email, keeps a masked one, flattens and shortens', () => {
    assert.equal(shownText('Bot of jane.doe@example.com'), 'Bot of (email hidden)')
    assert.equal(shownText('j***@example.com'), 'j***@example.com')
    assert.equal(shownText('a\n\u001b b‮'), 'a b')
    assert.equal(shownText('x'.repeat(200)).length, 80)
  })

  test('no whole folder path or id field reaches the panel', () => {
    const shown = JSON.stringify(reading({ usage: { body: fixture('usage').replace('Garden Bot', 'jane@example.com') } }))
    assert.doesNotMatch(shown, /\/srv\/|jane@|4242|34200/)
  })
})
