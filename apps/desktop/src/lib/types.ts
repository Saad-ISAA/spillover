// The JSON the `spillover` program prints for the desktop app (docs/state-json.md). Keys whose
// value is null are left out by the program, so every optional field may be missing.

export type WindowKind = "five_hour" | "seven_day" | "spend_limit";
export type Outlook = "tooEarly" | "idle" | "full" | "lastsUntilReset" | "runsOut";

export interface Forecast {
  windowStart: string;
  resetsAt: string;
  used: number;
  elapsedFraction: number;
  paceDelta: number;
  outlook: Outlook;
  runsOutAt?: string;
  early?: number;
  projected?: number;
  urgency: number;
}

export interface UsageWindow {
  kind: WindowKind;
  used: number;
  reported: number;
  resetsAt: string;
  forecast?: Forecast;
  cap?: number;
  capReached: boolean;
}

export interface AccountUsage {
  capturedAt: string;
  model?: string;
  peak: number;
  windows: UsageWindow[];
  outOfRoom: boolean;
}

export interface UsagePoint {
  at: string;
  fiveHour?: number;
  fiveHourResetsAt?: string;
  sevenDay?: number;
  sevenDayResetsAt?: string;
}

export interface Account {
  id: string;
  name: string;
  isDefault: boolean;
  configDir?: string;
  folders: string[];
  usage?: AccountUsage;
  history: UsagePoint[];
  statusline: boolean;
  running: number;
  sameLoginAs: string[];
  autoUnavailable: boolean;
  /** Its login belongs to an organization (Team, Enterprise): a move there is confirmed first. */
  organization: boolean;
  /** Organization accounts: Auto may move chats here. */
  autoMovesAllowed: boolean;
}

export interface Resolved {
  kind: "unrouted" | "routed" | "refused";
  profileId?: string;
  via?: string;
  auto: boolean;
  fromUnassignedChoice: boolean;
  message?: string;
  /** The folder is in a git worktree without a route of its own: `via` is its main repository's
   *  route. */
  viaMainRepository?: boolean;
}

export interface Folder {
  path: string;
  exact?: string;
  resolution: Resolved;
  assigned: boolean;
  recent: boolean;
  openIn: string[];
  /** What its chats run on (older cores leave it out). */
  runsOn?: RunsOn;
  /** The accounts Auto is limited to here; missing when Auto may use every account. */
  autoAccounts?: AutoAccounts;
  /** The tool servers its chats start without; missing when nothing is chosen here or above. */
  leftOutServers?: LeftOutServers;
}

export interface LeftOutServers {
  leaveOut: string[];
  /** The folder the choice is set on. */
  setOn: string;
  /** Set on the folder itself. */
  own: boolean;
}

/** A tool server's name and where it comes from; never its settings. */
export interface ToolServer {
  name: string;
  /** Missing for one left out earlier that is not set up here now. */
  from?: string;
  /** Every chat starts a process for it. */
  process: boolean;
  warning?: string;
}

export interface FolderServersAnswer {
  folder: string;
  choice?: LeftOutServers;
  servers: ToolServer[];
  problem?: string;
  /** That Spillover's MCP servers are chosen under MCP, not here. */
  underMcp?: string;
}

export interface AutoAccounts {
  /** The assigned folder the choice is set on (this one or one above it). */
  folder: string;
  accounts: AutoAccount[];
  /** Every chosen account Auto can use is full. */
  allFull: boolean;
  roomAt?: string;
  /** What the person should know, in the core's words. */
  notes: string[];
}

export interface AutoAccount {
  id: string;
  name: string;
  /** Why Auto ignores it. */
  problem?: "removed" | "signedOut" | "folderMissing" | "notInOrder";
  organization: boolean;
  /** Auto may move chats into it. */
  receivesMoves: boolean;
  full: boolean;
}

/** own: the folder's account; any: the switched-on one with the most limit left; off: none. */
export type TierAccounts = "own" | "any" | "off";

/** A folder's model setting, the folder it comes from, and what a chat started now runs on. */
export interface RunsOn {
  /** usual, haiku, sonnet, opus or tier:quick. */
  setting: string;
  /** The folder it is set on; missing when nothing is set on the folder or above it. */
  setOn?: string;
  /** `setOn` is the main repository of this git worktree. */
  viaMainRepository: boolean;
  /** Missing when Claude picks the model as usual. */
  model?: string;
  /** Through the gateway, on another provider's model. */
  gateway: boolean;
  /** For a tier: which of your Claude accounts its chats may start on (missing before 0.1.31). */
  accounts?: TierAccounts;
  /** The Claude account a chat started now would start on, by name, when one would. */
  account?: string;
  fallback?: string;
  summary: string;
  /** The ops bot's folder: it is offered no tier. */
  opsBot?: boolean;
}

/** One thing a folder can be set to; a `warning` is accepted first (`--yes`). */
export interface FolderModelChoice {
  id: string;
  title: string;
  warning?: string;
}

export type SessionStateName = "matches" | "stale" | "refusedNow" | "unknownAccount" | "background";

export interface Session {
  pid: number;
  cwd?: string;
  editor?: string;
  startedAt?: string;
  conversationId?: string;
  actualProfileId?: string;
  state: SessionStateName;
  expected?: string;
  /** The Herdr terminal the chat runs in (`t7`), when it runs in one. */
  herdrTerminal?: string;
  /** The chat runs in Orca: an Orca chat, or a claude typed into an Orca terminal. */
  orca?: "chat" | "terminal";
}

/** `spillover chats resume <conversation-id> --json`. */
export interface ResumeReport {
  conversationId: string;
  outcome: "resumed" | "notReachable" | "off" | "notDue" | "needsYou" | "failed";
  message?: string;
}

/** `spillover chats move <pid> --json`. */
export interface MoveReport {
  outcome: "done" | "resumed" | "workStopped" | "closed" | "needsYou" | "needsConfirmation" | "failed" | "dropped" | "skipped";
  notice?: "success" | "info" | "error";
  message?: string;
  conversationId?: string;
  folder?: string;
  targetProfileId?: string;
  /** needsYou: once answered, Continue (`chats continue <id> --moved`) tells it to resume its work. */
  continueResumesWork?: boolean;
}

/** `spillover chats check --json`. */
export interface ResumeCheck {
  stoppedChats: StoppedChat[];
  due: { conversationId: string; title?: string; cwd: string; targetProfileId: string }[];
}

/** `spillover chats prepare <id> --json`. */
export interface PrepareReport {
  conversationId: string;
  targetProfileId: string;
  outcome: "ready" | "failed";
  message: string;
}

export interface OpenWindow {
  folder: string;
  pids: number[];
}

export interface EditorState {
  id: string;
  name: string;
  status: "connected" | "notConnected" | "otherWrapper" | "notFound";
  otherWrapper?: string;
  extensionVersion?: string;
  contract?: "ok" | "extensionNotFound" | "wrapperSettingMissing" | "wrapperScopeChanged";
}

export interface SetupState {
  editors: EditorState[];
  launcherInstalled: boolean;
  shellConnected: boolean;
  shellFiles: string[];
  usageTimer?: boolean;
  /** Herdr terminals: `hc` found, and Spillover's use of it turned on. */
  herdr?: { found: boolean; on: boolean };
  /** Orca: installed here, and Spillover's setup turned on (`spillover orca on`). */
  orca?: { found: boolean; on: boolean };
  /** Linux: this app starts at login (an XDG autostart entry). */
  startAtLogin?: boolean;
  /** When limits were last refreshed on this computer, and by what. */
  limitsRefresh?: LimitsRefreshState;
}

export interface LimitsRefreshState {
  at: string;
  /** app, mac-app, background or command. */
  by: string;
  /** Account id to signed-out, rate-limited, no-reading, no-claude or failed. */
  problems?: Record<string, string>;
}

export interface Policy {
  unassigned?: string;
  threshold: number;
  runOutMinutes: number;
  moveOpenChats: boolean;
  resumeChats: boolean;
  order: string[];
  unavailable: string[];
}

export interface StoppedChat {
  conversationId: string;
  title?: string;
  cwd: string;
  stoppedAt: string;
  profileId: string;
  targetProfileId?: string;
  /** Why its folder is refused, and what to do about it. */
  problem?: string;
  pausedAtCap: boolean;
  expected?: string;
  roomSince?: string;
  attemptedAt?: string;
  outcome?: string;
  tries?: number;
  retrying: boolean;
  missed: boolean;
}

export interface McpLogin {
  name: string;
  /** Scheme, host and path only. */
  address: string;
  port: number;
  /** A token entry is always ready; a sign-in entry once it is signed in. */
  signedIn: boolean;
  /** Takes a token (never sent to the app), so there is nothing to sign in to. */
  token: boolean;
  /** Every folder gets it by default; false means only folders that turn it on. */
  everywhere: boolean;
}

export interface McpFolder {
  folder: string;
  /** Names of the servers this folder's chats get. */
  on: string[];
  /** The folder has its own choice instead of the defaults. */
  custom: boolean;
  /** Of Spillover's servers, those the folder's normal setup has too: turned off, that one starts instead. */
  alsoOwn?: string[];
}

export interface McpCandidate {
  /** Pass to `mcp share`. */
  id: string;
  name: string;
  address: string;
  token: boolean;
  /** Where it is set up now: "account, folder (as name)". */
  places: string[];
}

/** A server the normal setup sets for one folder only (Claude's local scope). Never its settings. */
export interface McpLocalServer {
  name: string;
  /** Absolute folder it is set for. */
  folder: string;
  /** stdio, http or sse. */
  kind: string;
  /** Sharing moves it into Spillover's MCP logins (same folder); otherwise into the user scope (every folder). */
  signsInOnce: boolean;
  /** "<name> is set only for <folder> in your normal setup and won't reach other accounts". */
  hint: string;
  /** What sharing it will do, shown before asking. */
  confirm: string;
}

/** Spillover's own MCP server (`spillover mcp-server`); older cores leave it out. */
export interface McpServerState {
  /** Every account's chats get the read-only server. */
  installed: boolean;
  /** The one bot set to get the act tools. */
  opsBot?: string | null;
}

export interface McpLoginsState {
  servers: McpLogin[];
  /** Servers in the accounts' settings that could move in, for every account. */
  candidates: McpCandidate[];
  /** Each folder on the Folders tab and the servers it gets. */
  folders: McpFolder[];
  /** Folder-only servers of the normal setup, which other accounts never get (older cores leave it out). */
  local?: McpLocalServer[];
}

export interface DelegateProvider {
  name: string;
  kind: "openai" | "anthropic" | "comfyui";
  baseURL: string;
  models: string[];
  hasKey: boolean;
  /** ComfyUI only: the workflow templates that run on it. */
  templates?: string[];
  /** ComfyUI only: the model files delegates may run there. */
  allowed?: string[];
}

export type MediaKind = "image" | "video";

/** A ComfyUI workflow template. */
export interface MediaTemplate {
  name: string;
  kind: MediaKind;
  provider: string;
  placeholders: string[];
}

/** What a model does with an input image (`--image`): needs one (an edit template), takes one, or has no place for one. */
export type ImageInput = "needs" | "takes" | "none";

export interface MediaOffer {
  ref: string;
  kind: MediaKind;
  provider: string;
  input?: ImageInput;
}

/** A model file on a ComfyUI server and what delegates can do with it. */
export interface ComfyModel {
  file: string;
  folder: string;
  provider: string;
  status: "usable" | "importable" | "unused" | "none";
  kind?: MediaKind;
  /** Usable: the templates that run it. */
  templates: string[];
  /** The server's own library workflows that load it, best first. */
  official: string[];
  /** The library's category of the first: image, video, audio, 3d, ... */
  family?: string;
  /** Whether the person lets delegates run it; one that is not is never picked, checked or run. */
  allowed: boolean;
}

export interface MediaTotals {
  model: string;
  kind: MediaKind;
  day?: string;
  made: number;
  runs: number;
  failures: number;
  videoSeconds: number;
  generationSeconds: number;
}

/** Images and video: `delegate.media` in the state. */
export interface MediaState {
  image: string[];
  video: string[];
  currentImage?: string;
  currentVideo?: string;
  health: DelegateModelHealth[];
  templates: MediaTemplate[];
  offered: MediaOffer[];
  /** What each ref does with an input image, where known. */
  imageInput?: Record<string, ImageInput>;
  /** Every ComfyUI server's model files as last seen. */
  comfyModels?: ComfyModel[];
  /** Last 7 days, most made first. */
  usage7Days: MediaTotals[];
}

/** What `spillover delegate image|video --json` prints. */
export interface MediaResult {
  paths: string[];
  model: string;
  seconds: number;
  skipped: { model: string; error: string }[];
}

export interface DelegateTotals {
  requests: number;
  failures: number;
  inputTokens: number;
  outputTokens: number;
}

/** The `delegate` section of `spillover state --json`. */
export interface DelegateState {
  providers: DelegateProvider[];
  models: string[];
  defaultModel?: string;
  nightModel?: string;
  nightStart: string;
  nightEnd: string;
  currentModel?: string;
  gatewayInstalled: boolean;
  gatewayRunning: boolean;
  port: number;
  instructions: boolean;
  usageToday: DelegateTotals;
  usage7Days: DelegateTotals;
  tiers: DelegateTier[];
  frequency: DelegateFrequency;
  /** The exact text the switch writes into ~/.claude/CLAUDE.md. */
  instructionsPreview: string;
  /** CLAUDE.md has a hand-written delegation section of its own. */
  instructionsConflict: boolean;
  /** Last 7 days, most-used first. */
  usageByModel: DelegateModelTotals[];
  /** Last 7 days, oldest first. */
  usageByDay: DelegateDayTotals[];
  /** What the last check or run found, per model. */
  modelHealth: DelegateModelHealth[];
  /** Missing from versions before images and video. */
  media?: MediaState;
  /** Missing before 0.1.31. */
  paused?: boolean;
  /** Signed-in Claude accounts as delegate targets (missing before 0.1.31). */
  claudeAccounts?: DelegateClaudeAccount[];
}

/** One signed-in Claude account as a delegate target. Off until switched on. */
export interface DelegateClaudeAccount {
  id: string;
  /** Its name, an email masked. */
  name: string;
  on: boolean;
  /** Percent of its limit used past which it is skipped. */
  cap: number;
  /** Percent used on its fullest window; absent when its limit is not known (then never used). */
  used?: number;
  left?: number;
  /** A run started now could go to it. */
  available: boolean;
  why: string;
  runs7Days: number;
  failures7Days: number;
}

export interface DelegateModelHealth {
  model: string;
  ok: boolean;
  /** Seconds since 1970. */
  checkedAt: number;
  /** The model that really answered, when the gateway handed the request to another one. */
  answeredBy?: string;
  /** Why the gateway does not serve this model (its provider has no key); the check sent nothing. */
  notServed?: string;
}

export type DelegateTierName = "quick" | "standard" | "heavy";
export type DelegateFrequency = "rarely" | "balanced" | "often";
export type DelegateClaude = "haiku" | "sonnet" | "opus";

export interface DelegateTier {
  tier: DelegateTierName;
  title: string;
  useFor: string;
  /** Its own models in order, by day and at night; empty means it uses Standard's. */
  models: string[];
  nightModels: string[];
  /** The first of each list. */
  model?: string;
  nightModel?: string;
  claude?: DelegateClaude;
  currentModel?: string;
}

export interface DelegateModelTotals extends DelegateTotals {
  model: string;
}

export interface DelegateDayTotals {
  day: string;
  requests: number;
  tokens: number;
}

/** One model's requests on one local day: `spillover delegate usage --json`. */
export interface DelegateUsageRow {
  day: string;
  model: string;
  requests: number;
  failures: number;
  inputTokens: number;
  outputTokens: number;
}

/** `spillover delegate gateway status --json`. */
export interface DelegateGatewayStatus {
  installed: boolean;
  running: boolean;
  answering: boolean;
  port: number;
  pid?: number;
  /** What keeps it up ("systemd"); absent when nothing does. */
  service?: string;
  /** Why no service keeps it up. */
  serviceNote?: string;
  /** Seconds since 1970; absent when it is down. */
  startedAt?: number;
  /** The last time it came back by itself or was restarted, and why. */
  lastRestart?: { at: number; reason: string };
  restarts: number;
}

export interface LoginChange {
  profileId: string;
  /** Masked email and organization, e.g. "j***@example.com (Acme)". */
  from: string;
  to: string;
  at: string;
}

export interface StateReport {
  schema: number;
  generatedAt: string;
  platform: "linux" | "macos" | "windows";
  home: string;
  accounts: Account[];
  routesProblem?: string;
  /** Accounts that started holding another Claude login, until the user says it is right. */
  loginChanges?: LoginChange[];
  mcpLogins?: McpLoginsState;
  mcpServer?: McpServerState;
  delegate?: DelegateState;
  folders: Folder[];
  /** Why the folders' models can't be read: every folder then runs Claude as usual. */
  folderModelsProblem?: string;
  /** Why the tool servers folders leave out can't be read: chats then start with all of them. */
  folderServersProblem?: string;
  folderModelChoices?: FolderModelChoice[];
  sessions: Session[];
  openWindows: OpenWindow[];
  headroom: { profileId: string; peak?: number }[];
  focusProfileId?: string;
  finding?: { profileId: string; kind: WindowKind; key: string };
  lastCapture?: string;
  setup: SetupState;
  policy: Policy;
  stoppedChats: StoppedChat[];
  launches: string[];
}

export interface Login {
  profileId: string;
  state: "loggedIn" | "loggedOut" | "error";
  email?: string;
  plan?: string;
  org?: string;
  error?: string;
}

export interface UsageSummary {
  profileId: string;
  days: number;
  total: { total: number; input: number; output: number; cacheCreation: number; cacheRead: number; messages: number };
  byDay: { date: string; tokens: number }[];
  week: { date: string; tokens: number }[];
  byModel: { name: string; tokens: number }[];
  byFolder: { name: string; tokens: number }[];
  costUSD?: number;
  unpricedModels: string[];
}

export interface HealthCheck {
  id: string;
  title: string;
  status: "ok" | "warning" | "failure" | "info";
  detail: string;
}

export interface SharingItem {
  item: string;
  label: string;
  state: "absent" | "local" | "linked";
  available: boolean;
  /** Linked by default when a new account is added. */
  suggested: boolean;
}

export interface Resolution {
  folder: string;
  resolution: Resolved;
  /** The accounts the folder starts from when it goes to Auto (missing: every account). */
  autoChoice?: AutoChoice;
}

export interface AutoChoice {
  accounts: string[];
  /** Where they come from. */
  note: string;
  /** The folders below with their own copy, for when these are changed. */
  copiesNote?: string;
}

export type Tone = "neutral" | "positive" | "warning" | "negative" | "data";

export type Section = "overview" | "usage" | "accounts" | "folders" | "sessions" | "mcp" | "delegates" | "setup" | "health";

/** `spillover orca status|on|off --json`. */
export interface OrcaStatus {
  /** on, off, alreadyOn, alreadyOff, status; or, when refused (nothing changed), busy (Orca
   *  agents are working or waiting: exit 3, run again with --force after asking) or refused
   *  (exit 4: another reason, such as Orca's database in use). */
  outcome: string;
  message: string;
  installed: boolean;
  running?: boolean;
  /** How Orca is run, when Spillover can stop and start it. */
  service?: string;
  dataDir: string;
  profile?: string;
  /** activeProfileId or onlyProfile. */
  profileSource?: string;
  on: boolean;
  claudeCommand?: string;
  routesThroughSpillover: boolean;
  /** Spillover's claude was set in Orca by hand before `orca on`; off leaves it. */
  claudeSetByHand?: boolean;
  sessionSearch: boolean;
  searchFolders: string[];
  backup?: string;
  /** After a restart: passed, or unavailable when Orca's log could not be read. */
  corruptionCheck?: "passed" | "unavailable";
}

/** `spillover connect herdr|orca [--check] --json`: what Spillover uses to reach the tool, whether
 *  it answers, and what it holds, each folder with the account it routes to. */
export type ConnectionTool = "herdr" | "orca";

export interface ConnectionSetting {
  key: string;
  label: string;
  value?: string;
  /** chosen (in Setup), environment, found, or missing. */
  source: "chosen" | "environment" | "found" | "missing";
}

export interface ConnectionAccount {
  /** The account's id, "auto" for an Auto folder; absent when no route covers the folder. */
  profileId?: string;
  name: string;
  /** route, auto, mainRepository, unrouted or refused. */
  source: string;
  routeFolder?: string;
}

export interface ConnectionChat {
  /** Herdr: the terminal's address. Orca: the agent's session id (may be empty). */
  id: string;
  title: string;
  tab?: string;
  kind: string;
  state?: string;
  conversationId?: string;
  folder?: string;
  account?: ConnectionAccount;
  /** An idle Herdr Claude chat that can move into Orca now. */
  movable: boolean;
}

export interface ConnectionSpace {
  id: string;
  name: string;
  folder?: string;
  account?: ConnectionAccount;
  chats: ConnectionChat[];
}

export interface ConnectionBot {
  id: string;
  name: string;
  agent: string;
  purpose?: string;
  paused: boolean;
  chats: number;
}

export interface ConnectionReport {
  tool: ConnectionTool;
  reachable: boolean;
  /** Not on this computer and nobody said where it is: nothing is wrong. */
  notFound?: boolean;
  reason?: string;
  version?: string;
  settings: ConnectionSetting[];
  spaces: ConnectionSpace[];
  bots: ConnectionBot[];
}

/** `spillover connect herdr|orca --tab on|off --json`: a tab of "Folders & bots". */
export interface FolderTab {
  tool: ConnectionTool;
  setUp: boolean;
  reason?: string;
  /** Missing when only asked whether it is set up. */
  groups?: FolderTabGroup[];
}

/** Rows of one computer: no title for this one. */
export interface FolderTabGroup { title?: string; note?: string; rows: FolderTabRow[] }

/** `folder`: the one its account and model are set on; without it the row is the name only, and
 *  `note` may say why. */
export interface FolderTabRow { name: string; folder?: string; note?: string }

/** `spillover connect move <terminal> --json` (and `connect moves --json`, a list of these). */
export interface ConnectionMoveRecord {
  id: string;
  conversationId: string;
  folder: string;
  herdrTerminal: string;
  herdrSocket?: string;
  space?: string;
  tab?: string;
  title: string;
  claudeOptions: string[];
  account?: string;
  orcaWorkspace?: string;
  orcaTerminal?: string;
  forced: boolean;
  status: "started" | "moved" | "rolledBack" | "failed";
  reason?: string;
  /** Moved, with something left over (such as the Herdr tab, when hc did not remove it). */
  warning?: string;
  herdrSnapshot?: { name?: string; labels: Record<string, string>; keep: boolean; claudeOptions: string[] };
  startedAt: string;
  finishedAt?: string;
}
