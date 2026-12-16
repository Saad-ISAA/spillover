// What the worker tells the panel. Both sides include this file.

/** One answer from Spillover, or why that one could not be shown. */
export type Part<T> = { ok: true; value: T } | { ok: false; why: string }

export type LimitWindow = {
  kind: string
  usedPercent: number
  leftPercent: number
  resetsAt: number | null
  outlook: string | null
  runsOutAt: number | null
  projectedAtReset: number | null
  capPercent: number | null
  capReached: boolean
}
export type AccountLimits = {
  name: string
  current: boolean
  readAt: number | null
  outOfRoom: boolean
  runningChats: number
  windows: LimitWindow[]
}
export type Usage = {
  days: number
  accounts: { name: string; tokens: number; messages: number }[]
  bots: { name: string; tokens: number; account: string | null }[]
}
export type ChatMove = {
  at: number
  kind: string
  /** The last part of the folder's path. */
  folder: string | null
  from: string | null
  to: string | null
  outcome: string | null
}
export type Moves = { events: ChatMove[]; more: boolean }
export type Spend = { calls: number; failures: number; tokens: number }
export type Delegates = {
  since: string
  nightStart: string
  nightEnd: string
  day: Spend
  night: Spend
  models: { name: string; day: number; night: number }[]
}
export type Gateway = {
  /** `silent`: the process runs but its port does not answer. `missing`: never installed. */
  state: 'up' | 'silent' | 'down' | 'missing'
  startedAt: number | null
  restarts: number
  lastRestartAt: number | null
  lastRestartReason: string | null
  service: string | null
}

export type Reading = {
  version: string | null
  limits: Part<AccountLimits[]>
  usage: Part<Usage>
  moves: Part<Moves>
  delegates: Part<Delegates>
  gateway: Part<Gateway>
}

export type Problem = {
  code:
    | 'no-workspace'
    | 'workspace-not-found'
    | 'workspace-ambiguous'
    | 'workspace-not-local'
    | 'bad-destination'
    | 'bad-path'
    | 'unreachable'
    | 'timed-out'
    | 'missing'
    | 'too-old'
    | 'server-failed'
    | 'unreadable'
    | 'ssh-missing'
    | 'ssh-host-key-unknown'
    | 'ssh-host-key-changed'
    | 'ssh-auth'
    | 'ssh-unreachable'
    | 'ssh-dropped'
    | 'ssh-failed'
  title: string
  detail: string
}

export type PanelState = {
  checking: boolean
  /** Null after a failed check, so old numbers never stay up. */
  reading: Reading | null
  problem: Problem | null
  /** The machine the reading came from, as the panel names it. */
  source: string | null
  lastGoodAt: number | null
}

export type WorkspaceChoice = { id: string; label: string }

declare module 'orca' {
  interface PluginRequests {
    state: { input: undefined; output: PanelState }
    refresh: { input: undefined; output: PanelState }
    workspaces: { input: undefined; output: WorkspaceChoice[] }
  }
  interface PluginPanelEvents {
    state: PanelState
  }
}
