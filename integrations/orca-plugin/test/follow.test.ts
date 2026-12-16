import assert from 'node:assert/strict'
import { describe, test } from 'node:test'
import { decide, focusOf, type Focus, type Listed, type Workspace } from '../src/follow.ts'

const row = (id: string, hostId: string | null): Workspace => ({ id, name: id, path: `/w/${id}`, hostId })
const LISTED: Listed = { workspaces: [row('here', 'local'), row('there', 'ssh:box'), row('loose', null), row('twin', 'local'), row('twin', 'runtime:box')], truncated: false }
const on = (id: string): Focus => ({ kind: 'workspace', id })

describe('which computer is shown', () => {
  test('this one when the focused workspace is certain to be on it, whatever is picked', () => {
    for (const ssh of ['', 'user@host', '-bad']) {
      assert.deepEqual(decide(on('here'), LISTED, ssh), { ssh: null, name: 'this computer', picked: false, why: 'The focused workspace is on it.' })
    }
  })

  const uncertain: [string, Focus, Listed, RegExp][] = [
    ['on another host', on('there'), LISTED, /lists the focused workspace on ssh:box/],
    ['not in the list', on('gone'), LISTED, /not in Orca's list/],
    ['in a list that is cut short', on('here'), { ...LISTED, truncated: true }, /cut short/],
    ['in a list that could not be read', on('here'), null, /couldn't list/],
    ['in the list twice', on('twin'), LISTED, /More than one/],
    ['on a host Orca does not record', on('loose'), LISTED, /doesn't record/],
    ['without an id', focusOf({}), LISTED, /didn't say/],
    ['not read yet', { kind: 'unread' }, LISTED, /didn't say/],
    ['none', focusOf(null), LISTED, /no focused workspace/]
  ]
  for (const [name, focus, listed, why] of uncertain) {
    test(`focused workspace ${name}: the pick, or this computer when nothing is picked`, () => {
      const picked = decide(focus, listed, ' user@host.example ')
      assert.deepEqual([picked.ssh, picked.name, picked.picked], ['user@host.example', 'user@host.example', true])
      assert.match(picked.why, why)
      const none = decide(focus, listed, ' ')
      assert.deepEqual([none.ssh, none.name, none.picked], [null, 'this computer', false])
      assert.match(none.why, why)
      assert.match(none.why, /No other computer is picked/)
    })
  }

  test('a pick that cannot be used is still named, not replaced by this computer', () => {
    assert.deepEqual(decide(focusOf(null), LISTED, 'user@host -v').ssh, 'user@host -v')
  })
})
