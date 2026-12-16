import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { delimiter, join } from 'node:path'
import { after, describe, test } from 'node:test'
import { findSshEnd, sshCheckCommand, sshDestination, sshProblem } from '../src/ssh.ts'
import { findAnswer, quotePath, unpack } from '../src/terminal-answer.ts'

const NONCE = '0123456789abcdef'

test('destinations: a host or user@host in plain characters, nothing else', () => {
  for (const good of ['user@host', 'host', 'my_alias', ' user@host-1.example.com ', 'first.last@192.0.2.7']) {
    assert.equal(sshDestination(good), good.trim())
  }
  for (const bad of [
    '', ' ', '-v', '-oProxyCommand=id', 'user@-v', 'user@host id', "user@'host'", 'user@"host"', 'user@host;id', 'user@host|id', 'user@host&',
    '$HOME@host', 'user@`id`', 'user@host\nid', 'user@host\\', 'user@*', 'user@host?', '~@host', 'a@b@c', '@host', 'user@', 'ssh://user@host',
    'user@host:22', 'user@hóst', `user@${'h'.repeat(300)}`
  ]) {
    assert.equal(sshDestination(bad), null, JSON.stringify(bad))
  }
})

// A stand-in ssh: notes its arguments, then runs the remote command with the far machine's shell
// and home folder, or fails as told. A stand-in Spillover answers there.
const root = mkdtempSync(join(tmpdir(), 'orca ssh '))
after(() => rmSync(root, { recursive: true }))
const bin = join(root, 'bin')
const farHome = join(root, "Sam's home")
const calls = join(root, 'calls')
for (const dir of [bin, join(farHome, 'my tools'), join(farHome, '.local/bin')]) mkdirSync(dir, { recursive: true })
function program(path: string, body: string) {
  writeFileSync(path, `#!/bin/sh\n${body}\n`)
  chmodSync(path, 0o755)
}
program(
  join(bin, 'ssh'),
  `printf '%s\\n' "ssh call" "$@" >> "$CALLS"
while [ "$1" != -- ]; do shift; done
[ -n "$SAYS" ] && printf '%s\\n' "$SAYS" >&2
[ "$MODE" = fail ] && exit "$CODE"
echo "Welcome to the far machine"
if [ "$MODE" = drop ]; then HOME="$FAR_HOME" "$FAR_SHELL" -c "$3" | head -c 90; exit 255; fi
HOME="$FAR_HOME" exec "$FAR_SHELL" -c "$3"`
)
const spillover = 'echo "far home: $HOME, args: $*"'
program(join(farHome, 'my tools/spillover'), spillover)
program(join(farHome, '.local/bin/far-spillover'), spillover)

type Run = { path?: string; local?: string; far?: string; mode?: 'run' | 'fail' | 'drop'; says?: string; code?: number; path_env?: string }
function run({ path = '~/my tools/spillover', local = '/bin/sh', far = '/bin/sh', mode = 'run', says = '', code = 255, path_env }: Run = {}) {
  rmSync(calls, { force: true })
  const command = sshCheckCommand('user@host', quotePath(path)!, NONCE).replace('sleep 60', 'sleep 0')
  const out = execFileSync(local, ['-c', command], {
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
    env: {
      HOME: join(root, 'near home'),
      PATH: path_env ?? `${bin}${delimiter}${process.env.PATH}`,
      CALLS: calls, FAR_HOME: farHome, FAR_SHELL: far, MODE: mode, SAYS: '', CODE: String(code)
    }
  })
  // A terminal shows both streams; here what ssh says is put where it would appear.
  const lines = out.replace(/(:SSH>>\n)/, `$1${says}\n`).split('\n')
  return { lines, argv: existsSync(calls) ? readFileSync(calls, 'utf8').trim().split('\n') : [] }
}
const sections = (lines: string[]) => {
  const answer = findAnswer(lines, NONCE)
  return answer.state === 'found' ? unpack(answer.payload) : assert.fail(answer.state)
}
const problem = (over: Run) => {
  const { lines } = run(over)
  assert.notEqual(findAnswer(lines, NONCE).state, 'found')
  const end = findSshEnd(lines, NONCE)
  assert.ok(end)
  return sshProblem(end, 'user@host', NONCE)
}

const shells = ['sh', 'bash', 'zsh', 'fish'].map((name) => {
  const path = (process.env.PATH ?? '').split(delimiter).map((dir) => join(dir, name)).find((file) => existsSync(file))
  return { name, path }
})

describe('the command over SSH', () => {
  for (const { name, path } of shells) {
    test(`reads through ${name} on both sides, with a space and an apostrophe in the path`, { skip: !path && `${name} is not installed` }, () => {
      for (const given of ['~/my tools/spillover', join(farHome, 'my tools/spillover')]) {
        const { lines, argv } = run({ path: given, local: path!, far: path! })
        const read = sections(lines)
        // The far machine's home, not this one's.
        assert.equal(read.get('version')!.body, `far home: ${farHome}, args: version`)
        assert.equal(read.get('delegate_spend')!.body, `far home: ${farHome}, args: mcp-server call delegate_spend`)
        assert.equal(argv.filter((line) => line === 'ssh call').length, 1)
        assert.equal(argv.at(-2), 'user@host')
      }
    })
  }

  test('never prompts, forwards nothing and leaves host key checking alone', () => {
    const { argv } = run()
    for (const option of ['BatchMode=yes', 'ConnectTimeout=10', 'ClearAllForwardings=yes', '-a', '-x', '--']) assert.ok(argv.includes(option), option)
    assert.doesNotMatch(argv.join('\n'), /StrictHostKeyChecking|KnownHosts|^-[ARL]$/m)
  })

  test('a bare name is also looked for in ~/.local/bin there', () => {
    assert.equal(sections(run({ path: 'far-spillover' }).lines).get('version')!.exit, 0)
    assert.equal(sections(run({ path: 'no-such-spillover' }).lines).get('version')!.exit, 127)
  })

  test('fits in the line a Mac terminal takes before its shell is ready', () => {
    const path = quotePath(`~/${'folder/'.repeat(12)}spillover`)!
    assert.ok(sshCheckCommand('first.last@host.example.com', path, NONCE).length < 1024)
  })
})

const CHANGED = `@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @
@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
IT IS POSSIBLE THAT SOMEONE IS DOING SOMETHING NASTY!
Offending ED25519 key in /Users/example/.ssh/known_hosts:1
Host key for host has changed and you have requested strict checking.
Host key verification failed.`

describe("ssh's failures", () => {
  for (const [code, says] of [
    ['ssh-host-key-changed', CHANGED],
    ['ssh-host-key-unknown', 'Host key verification failed.'],
    ['ssh-host-key-unknown', 'No ED25519 host key is known for host and you have requested strict checking.\nHost key verification failed.'],
    ['ssh-auth', 'user@host: Permission denied (publickey,password).'],
    ['ssh-auth', 'Received disconnect from 192.0.2.7 port 22:2: Too many authentication failures'],
    ['ssh-unreachable', 'ssh: Could not resolve hostname host: Name or service not known'],
    ['ssh-unreachable', 'ssh: Could not resolve hostname host: nodename nor servname provided, or not known'],
    ['ssh-unreachable', 'ssh: connect to host host port 22: Connection refused'],
    ['ssh-unreachable', 'ssh: connect to host host port 22: Operation timed out'],
    ['ssh-unreachable', 'Connection timed out during banner exchange'],
    ['ssh-dropped', 'Connection closed by 192.0.2.7 port 22'],
    ['ssh-failed', 'Load key "/Users/example/.ssh/id": Permission denied\nsomething new']
  ] as const) {
    test(`${code}: ${says.split('\n')[0]!.slice(0, 60)}`, () => {
      const found = problem({ mode: 'fail', says })
      assert.equal(found.code, code)
      // Nothing ssh printed is repeated.
      assert.doesNotMatch(`${found.title} ${found.detail}`, /192\.0\.2\.7|\.ssh\/|publickey|something new/)
    })
  }

  test('a changed key is never answered with "remove the old one"', () => {
    const { detail } = problem({ mode: 'fail', says: CHANGED })
    assert.match(detail, /intercepting/)
    assert.doesNotMatch(detail, /remove|delete|ssh-keygen/i)
  })

  test('a connection that drops halfway', () => {
    assert.equal(problem({ mode: 'drop' }).code, 'ssh-dropped')
  })

  test('a login that may not run commands', () => {
    assert.match(problem({ mode: 'fail', code: 1, says: 'This account is currently not available.' }).detail, /exit 1/)
  })

  test('no ssh on this computer', () => {
    const none = join(root, 'empty')
    mkdirSync(none, { recursive: true })
    program(join(none, 'sleep'), 'exit 0')
    program(join(none, 'sh'), 'exec /bin/sh "$@"')
    assert.equal(problem({ path_env: none }).code, 'ssh-missing')
  })

  test('wrapped lines read the same', () => {
    const { lines } = run({ mode: 'fail', says: CHANGED })
    const narrow = lines.flatMap((line) => line.match(/.{1,13}/g) ?? [''])
    assert.equal(sshProblem(findSshEnd(narrow, NONCE)!, 'user@host', NONCE).code, 'ssh-host-key-changed')
  })
})
