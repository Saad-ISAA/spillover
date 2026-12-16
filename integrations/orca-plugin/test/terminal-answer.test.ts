import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { describe, test } from 'node:test'
import { checkCommand, findAnswer, quotePath, squash, unpack } from '../src/terminal-answer.ts'
import { payload, terminal, TOOLS } from './answers.ts'

const NONCE = 'a1b2c3'
const COMMAND = checkCommand("'spillover'", NONCE)
const found = (lines: string[]) => {
  const answer = findAnswer(lines, NONCE)
  assert.equal(answer.state, 'found')
  return answer.state === 'found' ? answer.payload : ''
}

describe('finding the answer', () => {
  test('a typed command alone is not an answer', () => {
    assert.deepEqual(findAnswer([`me@box:~$ ${COMMAND}`], NONCE), { state: 'waiting' })
  })

  for (const width of [20, 76, 80, 10_000]) {
    test(`survives wrapping at ${width} columns, markers included`, () => {
      assert.equal(found(terminal(NONCE, COMMAND, payload(), width)), payload())
    })
  }

  test('survives colours, titles, carriage returns and padding', () => {
    const lines = terminal(NONCE, COMMAND, payload()).map((line) => `\u001b[32m${line}\u001b[0m  \r`)
    lines.unshift('\u001b]0;me@box: ~\u0007\u001b[?2004h\u001b(Bme@box:~$ ')
    lines.push('\u001b]8;;https://example.com\u001b\\me@box:~$ ')
    assert.equal(found(lines), payload())
  })

  test('takes this check, not an earlier one in the same terminal', () => {
    const earlier = terminal('000000', COMMAND, payload({ version: { body: '0.0.1' } }))
    assert.equal(found([...earlier, ...terminal(NONCE, COMMAND, payload())]), payload())
    assert.deepEqual(findAnswer(earlier, NONCE), { state: 'waiting' })
  })

  test('waits while the answer is still printing', () => {
    assert.deepEqual(findAnswer(terminal(NONCE, COMMAND, payload()).slice(0, -2), NONCE), { state: 'waiting' })
  })

  test('says so when the start scrolled away', () => {
    assert.deepEqual(findAnswer(terminal(NONCE, COMMAND, payload()).slice(-6), NONCE), { state: 'cut' })
  })

  test('squash drops everything but printable characters', () => {
    assert.equal(squash(['\u001b[1;31ma b\u001b[K', '\tc\u0000é']), 'abc')
  })
})

describe('unpacking', () => {
  test('gives every section with its exit code', () => {
    const sections = unpack(payload({ usage: { exit: 2 } }))
    assert.deepEqual([...sections.keys()], ['version', 'server', ...TOOLS, 'gateway'])
    assert.deepEqual(sections.get('usage'), { exit: 2, body: '' })
    assert.equal(sections.get('version')!.body, '0.1.29')
  })

  test('refuses anything damaged', () => {
    const good = payload()
    const middle = good.length >> 1
    for (const bad of ['', 'zsh: command not found', 'AAAA', good.slice(0, -8), good.slice(0, middle) + 'Job1' + good.slice(middle), good.slice(0, middle) + good.slice(middle + 4)]) {
      assert.throws(() => unpack(bad))
    }
  })
})

describe('the command', () => {
  test('quotes the path as one word, or refuses it', () => {
    assert.equal(quotePath(' /opt/my tools/spillover '), "'/opt/my tools/spillover'")
    assert.equal(quotePath('~/bin/spillover'), `"$HOME"'/bin/spillover'`)
    assert.equal(quotePath('$(touch x)'), "'$(touch x)'")
    assert.equal(quotePath("/Users/me/Sam's tools/spillover"), `'/Users/me/Sam'"'"'s tools/spillover'`)
    for (const bad of ['', '  ', 'a\\b', 'a\nb', 'a\u001bb', '-rf']) assert.equal(quotePath(bad), null)
  })

  test('is one line, and only runs read commands', () => {
    assert.doesNotMatch(COMMAND, /\n/)
    assert.deepEqual(COMMAND.match(/mcp-server \w+|gateway status|--act/g), ['mcp-server status', 'mcp-server call', 'gateway status'])
  })

  test('runs in a real shell against a stand-in Spillover', () => {
    const dir = mkdtempSync(join(tmpdir(), "orca's plugin "))
    try {
      const stand = join(dir, 'spillover')
      writeFileSync(stand, '#!/bin/sh\necho "args: $*"\necho noise >&2\n[ "$3" != usage ]\n')
      chmodSync(stand, 0o755)
      const command = checkCommand(quotePath(stand)!, NONCE).replace('sleep 60', 'sleep 0')
      const out = execFileSync('sh', ['-c', command], { encoding: 'utf8' })
      const sections = unpack(found(out.split('\n')))
      assert.deepEqual(sections.get('version'), { exit: 0, body: 'args: version' })
      assert.deepEqual(sections.get('usage'), { exit: 1, body: 'args: mcp-server call usage' })
      assert.deepEqual(sections.get('gateway'), { exit: 0, body: 'args: delegate gateway status --json' })
      const missing = checkCommand(quotePath(join(dir, 'nope'))!, NONCE).replace('sleep 60', 'sleep 0')
      assert.equal(unpack(found(execFileSync('sh', ['-c', missing], { encoding: 'utf8' }).split('\n'))).get('version')!.exit, 127)
    } finally {
      rmSync(dir, { recursive: true })
    }
  })
})
