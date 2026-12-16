import assert from 'node:assert/strict'
import { describe, test } from 'node:test'
import type { PanelState } from '../src/protocol.ts'
import { readSections } from '../src/reading.ts'
import { unpack } from '../src/terminal-answer.ts'
import { clock, duration, moveLine, sourceLine, statusItem, summary, tightest, tokens, windowLine, windowTone } from '../src/view.ts'
import { payload, type Sections } from './answers.ts'

const NOW = Date.parse('2027-03-01T10:00:00Z')
const PICKED = { name: 'user@host', picked: true, why: 'Orca reports no focused workspace.' }
const HERE = { name: 'this computer', picked: false, why: 'The focused workspace is on it.' }
const read = (changes: Sections = {}) => readSections(unpack(payload(changes)))
const state = (over: Partial<PanelState> = {}): PanelState => ({
  rev: 1, checking: false, computer: PICKED, reading: read(), problem: null, lastGoodAt: NOW - 60_000, ...over
})
const status = (s: PanelState) => {
  const item = statusItem(s, NOW, 'en-GB', 'UTC')
  return [item.text, item.tone, item.tooltip]
}
const accounts = () => {
  const { limits } = read()
  return limits.ok ? limits.value : assert.fail()
}

test('numbers and times', () => {
  assert.deepEqual([0, 999, 1000, 15_400, 999_000, 4_200_000, 1_234_567_890].map(tokens), ['0', '999', '1K', '15.4K', '999K', '4.2M', '1.2B'])
  assert.equal(clock(NOW, NOW, 'en-GB', 'UTC'), '10:00')
  assert.match(clock(Date.parse('2027-03-02T06:00:00Z'), NOW, 'en-GB', 'UTC'), /^Tue.* 2 Mar.*6:00$/)
  assert.deepEqual([20_000, 300_000, 5_400_000, 200_000_000].map(duration), ['under a minute', '5 min', '1 h 30 min', '2 days'])
})

describe('limit forecasts', () => {
  test('say where each window is heading', () => {
    const [five, week] = accounts()[0]!.windows
    assert.equal(windowLine(five!, NOW, 'en-GB', 'UTC'), 'Lasts until the reset (50% used by then), resets 12:00')
    assert.match(windowLine(week!, NOW, 'en-GB', 'UTC'), /^Runs out Tue.*6:00 at this rate, resets Fri.*12:00, cap 80%$/)
    assert.equal(windowTone(five!, NOW), 'neutral')
    assert.equal(windowTone(week!, NOW), 'warning')
    assert.equal(windowTone({ ...week!, capReached: true }, NOW), 'danger')
  })

  test('a window that reset since the reading claims nothing', () => {
    const [five, week] = accounts()[0]!.windows
    const later = Date.parse('2027-03-01T13:00:00Z')
    assert.equal(windowLine(five!, later), 'Reset since the last reading')
    const onlyFive = { ...accounts()[0]!, windows: [five!] }
    assert.equal(tightest(onlyFive, later), null)
    assert.equal(tightest(accounts()[0]!, NOW)?.kind, week!.kind)
  })
})

test('every kind of move reads as a sentence', () => {
  const { moves } = read()
  assert.deepEqual(moves.ok && moves.value.events.map(moveLine), [
    'Resumed from j***@example.com on Default (resumed)',
    'Stopped at the limit on j***@example.com',
    'Moved from Default to acct-ffffffffffff',
    'Not started: Default is at its cap',
    'Moved from Herdr into Orca (done)'
  ])
})

describe('the status bar item', () => {
  test('current account, its tightest limit and the gateway', () => {
    const [text, tone, tooltip] = status(state())
    assert.equal(text, 'user@host: Default 22% left · gateway up')
    assert.equal(tone, 'warning')
    assert.match(tooltip!, /^Numbers from user@host, your pick\. Orca reports no focused workspace\. Weekly limit: Runs out.*\. Read 9:59$/)
  })

  test('gateway down', () => {
    const down = read({ gateway: { body: '{"answering":false,"installed":true,"running":false,"restarts":0}' } })
    assert.equal(status(state({ reading: down }))[0], 'user@host: Default 22% left · gateway down')
  })

  test('parts that could not be read', () => {
    const blind = read({ limit_forecast: { exit: 1 }, gateway: { exit: 1 } })
    assert.equal(status(state({ reading: blind }))[0], 'user@host: limits unknown · gateway unknown')
  })

  test('a failed check shows no old numbers, only which computer failed and when it last worked', () => {
    const problem = { code: 'unreachable', title: "Couldn't check user@host", detail: 'Refresh.' } as const
    const failed = state({ reading: null, problem })
    assert.deepEqual(status(failed), ['user@host: no data', 'warning', "No numbers from user@host, your pick. Orca reports no focused workspace. Couldn't check user@host. Last read 9:59."])
    assert.match(status({ ...failed, lastGoodAt: null })[2]!, /Not read since Orca started/)
    assert.equal(summary(failed, NOW), "No numbers from user@host, your pick. Orca reports no focused workspace. Couldn't check user@host. Refresh.")
  })

  test('names this computer, and says when it is still deciding', () => {
    assert.equal(status(state({ computer: HERE }))[0], 'This computer: Default 22% left · gateway up')
    assert.equal(sourceLine(state({ computer: HERE })), 'Numbers from this computer. The focused workspace is on it.')
    assert.equal(sourceLine(state({ computer: HERE, reading: null })), 'Reading this computer. The focused workspace is on it.')
    const deciding = state({ checking: true, computer: null, reading: null, lastGoodAt: null })
    assert.equal(status(deciding)[0], 'Spillover: checking')
    assert.equal(sourceLine(deciding), 'Working out which computer to show.')
  })

  test('stays within the lengths Orca accepts, or it would keep the old text', () => {
    const name = `user@${'a'.repeat(240)}.example`
    const [text, , tooltip] = status(state({ computer: { ...PICKED, name, why: 'x'.repeat(200) } }))
    assert.ok(text!.length <= 64 && tooltip!.length <= 256)
    assert.match(text!, /^user@aaaaaaa…aaa\.example: Default/)
  })
})
