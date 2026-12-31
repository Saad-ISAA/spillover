# The JSON interface for desktop front ends

The macOS app links the Swift core directly. Every other front end (the Tauri desktop app in
`apps/desktop`, and anything built later) talks to the `spillover` command instead: it runs the
command, reads the JSON it prints, and runs another command for every action. The front end holds
no rules of its own. Forecasts, urgency, which account has the most room, how a folder resolves,
which sessions are on the wrong account and what a stopped chat is waiting for are all worked out
in the core and arrive ready to show.

This page lists the read commands, their output, and the commands that change things.

## Conventions

- Output is UTF-8 JSON with keys sorted. Dates are ISO 8601 in UTC (`2026-12-09T12:41:36Z`).
- A key whose value is unknown is left out rather than sent as `null`. Front ends treat a missing
  key as "not known".
- Percentages are numbers from 0 to 100 (they can be fractional). Durations are seconds.
- Account ids are the short ids from `spillover profile list` (`default`, `work`, ...).
  `default` is always present and is the user's normal Claude login.
- Folder paths are absolute, with no trailing slash. `home` in the state lets a front end show
  them as `~/...`.
- Emails are always masked (`m***@example.com`). No command prints a credential.
- A command that fails exits non-zero and prints a one-line reason on standard error.
  Wrong or missing arguments exit with status 2 and print how to call the command; an unknown
  account id exits with status 1.
- Action commands print a short sentence for people on success. Front ends ignore it and read
  the state again.

## `spillover state`

Everything the main window and the tray panel show, in one object. It reads files and the process
list only: it does not call Claude, check logins or read session logs, so it is cheap enough to
run every few seconds.

Top level:

| Key | Meaning |
| --- | --- |
| `schema` | Version of this format. Currently `1`. A front end refuses a higher major version. |
| `generatedAt` | When the report was made. |
| `platform` | `linux` or `macos`. Front ends hide features the platform does not offer. |
| `home` | The user's home folder. |
| `accounts` | Every account, Default first, in display order. See below. |
| `routesProblem` | Present only if the folder assignments cannot be read. Claude refuses to start in every folder until it is fixed, so the UI shows it prominently. |
| `folders` | Folders with an account or a model set, folders with an open Claude chat, and recently opened editor folders (up to 30). |
| `folderModelsProblem` | Present only if the folders' models cannot be read. Every folder then runs Claude as usual. |
| `folderServersProblem` | Present only if the choices of tool servers to leave out cannot be read. Every chat then starts with all of them. |
| `folderModelChoices` | What a folder's model can be set to: `id`, `title` and, for a tier, the `warning` to accept first. Tiers are listed only when delegate models are set up. |
| `sessions` | Claude processes running now. |
| `openWindows` | Sessions grouped by editor folder: `folder` and the `pids` of the chats in it. |
| `headroom` | Accounts ranked by room left: `profileId` and `peak` (fullest limit, missing if no reading). |
| `focusProfileId` | The account the charts open on: the one with the most urgent forecast, otherwise the first with a reading. |
| `finding` | The single most urgent warning, if any: `profileId`, `kind` (`five_hour` or `seven_day`) and `key`. `key` changes when the warning changes, so a front end can remember that the user dismissed it. |
| `lastCapture` | When any account last reported its limits. |
| `setup` | What is connected. See below. |
| `policy` | Automatic switching settings. See below. |
| `stoppedChats` | Chats stopped by a usage limit or a cap, and what happens to them. See below. |
| `delegate` | Delegates (headless agents on other model providers). See below. |
| `launches` | Recent lines from the launch log, newest first. Arguments and prompts are never logged. |

### Accounts

| Key | Meaning |
| --- | --- |
| `id`, `name`, `isDefault` | Identity. |
| `configDir` | The account's Claude configuration folder. Missing for Default, which uses Claude's own default. |
| `folders` | Folders assigned to this account. |
| `usage` | The latest limits reading, missing until Claude has reported one. |
| `history` | Recorded readings for the charts: `at`, `fiveHour`, `sevenDay` and the reset time of each window. |
| `statusline` | Whether limit tracking is installed for this account. |
| `running` | Claude sessions running on this account now. |
| `sameLoginAs` | Other accounts logged in to the same Claude account (they share limits). |
| `autoUnavailable` | Automatic switching skips this account (for example, it is not logged in). |
| `organization` | The login belongs to an organization (Team or Enterprise plan, from Claude's status check, else Claude's own record): its admins may be able to read chats moved there. Moving a chat there asks first. |
| `autoMovesAllowed` | For an organization account: Auto may move chats (with their history) there. Off unless the person turned it on (`spillover policy org-moves <id> on`). |

`usage` holds `capturedAt`, `model`, `peak` (the fullest window), `outOfRoom` (at or over the
switching threshold or a cap) and `windows`. Each window has:

| Key | Meaning |
| --- | --- |
| `kind` | `five_hour` (the session limit) or `seven_day` (the weekly limit). |
| `used` | Percentage used now. A window whose reset time has passed counts as 0. |
| `reported` | The percentage as Claude last reported it. |
| `resetsAt` | When the window resets. |
| `cap` | The user's own cap for this window, if set. |
| `capReached` | `used` is at or over the cap. |
| `forecast` | Where the current pace leads. Missing once the window has reset. |

A forecast has `windowStart`, `resetsAt`, `used`, `elapsedFraction` (0 to 1: how much of the
window has gone), `paceDelta` (percentage points ahead of an even pace; negative is behind),
`outlook`, and `urgency`:

| `outlook` | Meaning | Extra keys |
| --- | --- | --- |
| `tooEarly` | Too little of the window has gone to say. | |
| `idle` | Nothing used yet. | |
| `full` | Used up until the reset. | |
| `lastsUntilReset` | It lasts. | `projected`: the percentage expected at the reset. |
| `runsOut` | It runs out before the reset. | `runsOutAt`, `early` (seconds before the reset). |

`urgency` orders warnings: 0 for nothing to report, 3 for a full window, and between 2 and 3 for
a window that runs out (the earlier, the higher).

### Folders

`spillover state --json <folder> …` adds these folders to the list, whatever is set on them.

| Key | Meaning |
| --- | --- |
| `path` | The folder. |
| `exact` | The assigned folder this one resolves through, when it is inside one. |
| `assigned`, `recent` | Whether it is assigned itself, and whether an editor opened it recently. |
| `resolution` | How Claude started here would be routed (below). |
| `openIn` | Editors with this folder open now (`code`, `cursor`, ...). |
| `runsOn` | What a chat started here runs on: `setting` (`usual`, `haiku`, `sonnet`, `opus`, `tier:quick`, `tier:standard`, `tier:heavy`), `setOn` (the folder it is set on, absent when nothing is set), `viaMainRepository`, `model` (what a chat started now gets, absent when Claude picks it), `gateway`, `fallback` (a tier's Claude model) and `summary`, all of it in one line. `opsBot` marks the ops bot's folder, which the apps offer no tier. |
| `autoAccounts` | The accounts Auto is limited to here; missing when Auto may use every account. `folder` (the assigned folder the choice is set on), `accounts` (each `id`, `name`, `problem` when Auto ignores it: `removed`, `signedOut`, `folderMissing` or `notInOrder`, `organization`, `receivesMoves`: whether Auto may move chats into it, and `full`), `allFull`, `roomAt` (when the first has room, while all are full) and `notes` (sentences to show). |
| `leftOutServers` | The tool servers (MCP) chats started here leave out: `leaveOut` (names), `setOn` (the folder it is set on) and `own` (set on this folder itself). `leaveOut` is empty when this folder keeps every server below one that leaves some out. Missing without a choice here or above. |

A resolution has `kind`: `unrouted` (the Default account, untouched), `routed` (with
`profileId`, `via` = the assigned folder that matched, `auto` when the account was chosen by
room, and `fromUnassignedChoice` when the route comes from the setting for unassigned folders),
or `refused` (with `message`: Claude will not start here, for example because the assigned account
was removed).

### Sessions

| Key | Meaning |
| --- | --- |
| `pid` | Process id. |
| `cwd` | Its folder, if readable. |
| `editor` | The editor it runs in, if any. |
| `startedAt` | When it started. |
| `conversationId` | The chat it belongs to, when known. |
| `actualProfileId` | The account it is running on. |
| `herdrTerminal` | The Herdr terminal it runs in (`t7`), when it runs in one. |
| `state` | `matches` (on the assigned account), `stale` (the folder now uses another account: `expected` names it), `refusedNow` (the folder would now be refused), `unknownAccount` (started with a configuration folder that is not a Spillover account), or `background` (a short helper run in a temporary folder). |

### Setup

`editors` lists each supported editor: `id`, `name`, `status` (`connected`, `notConnected`,
`otherWrapper` with `otherWrapper` naming it, or `notFound`), and when the Claude extension was
checked, `extensionVersion` and `contract` (`ok`, `extensionNotFound`, `wrapperSettingMissing`,
`wrapperScopeChanged`). Also `launcherInstalled`, `shellConnected`, `shellFiles` (the shell files
the terminal block goes in, shortened with `~`), `herdr` (`found`: Herdr's `hc` command is on
the PATH or in `~/.local/bin`; `on`: Spillover's use of it is turned on), `limitsRefresh` (when
limits were last refreshed on this computer: `at`, `by` (`app`, `mac-app`, `background` or
`command`) and `problems`, account id to `signed-out`, `rate-limited`, `no-reading`, `no-claude` or
`failed` for accounts whose last check did not refresh; missing when never) and, on Linux only,
`usageTimer` (whether the background limits refresh is installed) and `startAtLogin` (whether the
desktop app starts at login).

### Policy

`unassigned` (missing for the Default account, `auto`, or an account id), `threshold` (the
percentage at which Auto moves on), `runOutMinutes`, `moveOpenChats`, `resumeChats`, `order`
(account ids in preference order) and `unavailable` (accounts Auto skips).

### Stopped chats

Each has `conversationId`, `title`, `cwd`, `profileId` (the account it stopped on),
`targetProfileId` (where it would resume; missing if its folder is now refused), `problem` (why the folder is
refused and what to do), `stoppedAt`,
`pausedAtCap`, and as known: `expected` (when its account has room again), `roomSince`,
`attemptedAt`, `outcome` (`resumed` or the reason it was not), `tries`, `retrying` and `missed`
(its account has had room for a long time, so it is left as it is). Reading the state never
changes this list.

### MCP logins

`mcpLogins` holds `servers` (Spillover's MCP logins), `candidates` (servers in the accounts'
settings that could move in), `folders` (the servers each listed folder's chats get, and `alsoOwn`: names of Spillover's servers that the folder's normal setup has too, which starts its own while Spillover's is off) and `local`:
the servers the normal setup sets for one folder only (Claude's local scope), which other accounts
never get. Each has `name`, `folder`, `kind` (`stdio`, `http` or `sse`), `signsInOnce` (sharing
moves it into the MCP logins, still for that folder only; otherwise into the user scope, every
folder), `hint` (one line to show) and `confirm` (what sharing will do, to show before asking).
Their commands, arguments, environment, headers and addresses never appear. Share one with
`spillover mcp local --share <name> --folder <folder> --yes`.

### Delegate

`providers` (each `name`, `kind` (`openai` or `anthropic`), `baseURL` (scheme, host and path),
`models` and `hasKey`; keys themselves never appear), `models` (every model name), `defaultModel`,
`nightModel`, `nightStart` and `nightEnd` (local `HH:mm`; the window may cross midnight),
`currentModel` (what a run started now would use), `gatewayInstalled`, `gatewayRunning` (the
gateway process Spillover started is alive; no request is made), `port`, `instructions` (the "Let
Claude delegate" block is in `~/.claude/CLAUDE.md`), and `usageToday` and `usage7Days`, each with
`requests`, `failures`, `inputTokens` and `outputTokens`.

`tiers` lists the kinds of work, each `tier` (`quick`, `standard` or `heavy`), `title`, `useFor`,
`models` and `nightModels` (in the order a run tries them; empty when it follows Standard's),
`model` and `nightModel` (the first of each, or null), `claude`
(`haiku`, `sonnet`, `opus` or null: the Claude subagent the instructions suggest instead) and
`currentModel`. `frequency` is `rarely`, `balanced` or `often`. `instructionsPreview` is the exact
block "Let Claude delegate" writes for these settings; `instructionsConflict` is true when
`~/.claude/CLAUDE.md` also has a delegation section of its own. `usageByModel` (most requests
first) and `usageByDay` (oldest first, each `day`, `requests` and `tokens`) cover the last 7 days.
`modelHealth` lists what the last check or run found per model: `model`, `ok`, `checkedAt` (epoch
seconds), `answeredBy` (set when the gateway quietly answered with another model) and `notServed`
(set when the gateway does not have the model, for instance because its provider has no key; the
check then sends nothing, and the text says why). A run uses
the first model of its list that is not failing.

A provider's `kind` can also be `comfyui`: a ComfyUI server, with no key and no chat models; its
`templates` lists the workflow templates that run on it. `media` holds images and video: `image`
and `video` (the lists, as `provider/model` refs, in the order a run tries them), `currentImage`
and `currentVideo` (what a run started now would use), `health` (`model` is the ref, `ok`,
`checkedAt`), `templates` (each `name`, `kind` (`image` or `video`), `provider` and
`placeholders`), `offered` (each `ref`, `kind` and `provider`: what the providers offered at the
last `spillover delegate media available`, plus every template) and `usage7Days` (per model, most
made first: `model`, `kind`, `made`, `runs`, `failures`, `videoSeconds`, `generationSeconds`).

## Other read commands

| Command | Output |
| --- | --- |
| `spillover profile logins [id] --json` | One entry per account: `profileId`, `state` (`loggedIn`, `loggedOut` or `error`), and when known `email` (masked), `plan`, `org`, `organization` (true for a Team or Enterprise plan), `error`. Runs Claude's own status check, so it takes a few seconds; front ends run it less often than `state`. |
| `spillover usage --json [--profile id] [--days n]` | One entry per account (or the one asked for) from the local session logs over `days` (1 to 90, default 14): `total` (`total`, `input`, `output`, `cacheCreation`, `cacheRead`, `messages`), `byDay` (`date` as `yyyy-MM-dd` and `tokens`, oldest first), `week` (the last seven days in the same form), `byModel` and `byFolder` (`name` and `tokens`, largest first), and `costUSD` and `unpricedModels` when prices are configured. Message content is never read. |
| `spillover usage --refresh --json [--profile id]` | Asks Claude for the limits of every account (or the one asked for), one account at a time, the way `/usage` does: no message is sent and no login data passes through Spillover. One entry per account: `profileId`, `outcome` (`checked`, `noLogin` when the account has no login to check with, `noReading` when Claude reported no limits, for example an API key account) and `capturedAt` of the reading now on record. Each account can take several seconds, so front ends call it for one account at a time and read `state --json` after each. |
| `spillover usage --follow --json` | Records limits Claude saved since the last look (a chat, the editor's usage panel) without running anything; prints the ids of the accounts with a newer reading. Cheap enough for every 30 seconds. |
| `spillover doctor --json` | The health checks: `id`, `title`, `status` (`ok`, `warning`, `failure`, `info`) and `detail`. |
| `spillover profile sharing <id> --json` | The configuration items an account can link from the normal setup: `item`, `label`, `state` (`absent`, `local`, `linked`), `available` (present in the normal setup) and `suggested` (linked by default for a new account). |
| `spillover route which <folder> --json` | `folder`, its `resolution` and `autoAccounts`, as above, and `autoChoice`: what the folder starts from when it goes to Auto (`accounts` as ids, the `folder` they were chosen for, a `note` that says so, and a `copiesNote` that names the folders below with their own copy); missing when that is every account. |
| `spillover route list --json` | Every assigned `folder` with its `profileId` (an account id or `auto`) and `autoAccounts`, as above. |
| `spillover route set <folder> auto --accounts <id,id,...>\|all` | Limits Auto in the folder to these accounts, or to none in particular. Without `--accounts` the folder keeps its choice, also the one from before it went to one account; without a choice, it takes the one of a limited folder above it. `*` also means every account; a list may end in a comma. Other words are refused. |
| `spillover profile create <name> --json` | After creating: `id`, `name`, `configDir`. |
| `spillover delegate media available --json` | Asks each Model Studio provider for its models list and prints the image and video models it offers, plus every workflow template: `ref`, `kind`, `provider`. Remembered for `state`. |
| `spillover delegate media check --json` | Checks each ref of both lists without making anything (Model Studio: listed by the provider; ComfyUI: the server answers and has the template's model files): `model`, `ok`, `checkedAt`. |

## Commands that change things

| Action | Command |
| --- | --- |
| Add an account | `spillover profile create <name> --json`, then `spillover profile share <id> <item...>` |
| Adopt an existing configuration folder | `spillover profile adopt <name> <dir>` |
| Rename, remove | `spillover profile rename <id> <name>`, `spillover profile remove <id> --unassign [--delete-dir]` |
| Log in, log out | `spillover profile login <id>` (interactive: the app runs it in a terminal window), `spillover profile logout <id>` |
| Link or unlink a shared item | `spillover profile share <id> <item> [--replace]` (`--replace` keeps a backup of a local copy), `spillover profile unshare <id> <item>` |
| Assign a folder | `spillover route set <folder> <id or auto>` |
| Remove an assignment | `spillover route unset <folder>` |
| Set a folder's model | `spillover folder model <folder> usual\|haiku\|sonnet\|opus` |
| Send a folder's chats to a delegate tier, after the person accepted the `warning` | `spillover folder model <folder> --tier quick\|standard\|heavy --yes` |
| Follow the folders above again | `spillover folder model <folder> --reset` |
| The tool servers of a folder, by name, and which are left out | `spillover folder servers <folder> --json`: `folder`, `choice` (as `leftOutServers`), `servers` (each `name`, `from`, `process`: whether it runs on this computer, and a `warning` to accept first), `problem`, and `underMcp`: a sentence that Spillover's MCP servers are chosen elsewhere, when there are any |
| Leave out tool servers | `spillover folder servers <folder> --leave-out <names> --yes`; `--none` for every server, `--reset` to follow the folders above |
| Folders without an assignment | `spillover policy unassigned default`, `auto` or an account id |
| Auto threshold, order | `spillover policy threshold <50-100>`, `spillover policy order <id,id,...>` |
| Moving and resuming chats | `spillover policy move-chats on/off`, `spillover policy resume-chats on/off`, `spillover policy herdr on/off`, `spillover policy org-moves <profile-id> on/off` (Auto may move chats into that organization account) |
| Caps | `spillover policy cap <id> week/session <percent or none>` |
| Connect or disconnect an editor | `spillover install --editor <id> [--force]` (`--force` replaces another tool's wrapper, restored on disconnect), `spillover uninstall --editor <id>` |
| Terminals | `spillover install --shell`, `spillover uninstall --shell` |
| Limit tracking | `spillover install --statusline --profile <id>`, `spillover uninstall --statusline --profile <id>` |
| Background limits refresh (Linux) | `spillover install --usage-timer`, `spillover uninstall --usage-timer` |
| Start the desktop app at login (Linux) | `spillover login-start on --app <path>`, `spillover login-start off` |
| Images and video | `spillover delegate media image\|video set <provider/model>,...`; `spillover delegate media import-workflow <file> --name <name> --kind image\|video --server <name>`; `spillover delegate media remove-workflow <name>`; a ComfyUI server: `spillover delegate provider add <name> comfyui <url>` |
| Make an image or a video | `spillover delegate image\|video "<prompt>" -o <file or folder> --json` (`--image <file>`, `--size WxH`, `-n N`, `--seconds N`, `--model <ref>`, `-t <seconds>`): prints `paths`, `model`, `seconds` (taken) and `skipped` (models that failed first, each `model` and `error`). |
| Undo everything | `spillover uninstall` |
| Open a folder in an editor | `spillover open <folder> --editor <id>` |
| A terminal on an account | `spillover-launch --account-shell <id> [folder]`, run in a terminal window: the launcher (the only program that replaces itself with another) starts a login shell on that account, in the folder or the home folder |

Every change keeps a backup of the file it edits and can be undone with the matching
`uninstall` command.

## Moving chats and resuming after limits

The logic is in the core; the macOS app calls it directly and other front ends through these
commands. Typing into a chat's panel needs the macOS app: elsewhere a chat whose background work
stopped, or whose limit reset, continues with the next message the user sends.

| Command | What it does and prints |
| --- | --- |
| `spillover chats move <pid> [--auto] [--confirmed] --json` | Moves the chat with this pid to the account its folder now uses. It waits for the chat's current reply (and any background task it started) to end, up to six hours, copies the conversation to the new account and ends the chat's process; its next message starts it on the new account with its history. `--auto` is for Auto folders: it does nothing unless moving open chats is on, the folder is set to Auto and the new account has room, and it is dropped if the old account gets room again meanwhile. Prints `outcome` (`done`, `resumed`, `workStopped`, `closed`, `needsYou`, `failed`, `dropped` or `skipped`), and when there is something to show `notice` (`success`, `info`, `error`) and `message`, plus `conversationId`, `folder` and `targetProfileId` when known. A chat in a Herdr terminal (with Herdr on) is started again in its terminal on the new account, and, when its background work stopped and resuming chats is on, told to resume it. `needsConfirmation`: the account belongs to an organization; nothing was done, `message` is the warning to show, and the move runs when asked again with `--confirmed`. `--auto` never moves a chat into an organization account unless `policy org-moves` allows it, nor into an account that has not been through Claude's first-run screens. `needsYou`: it was started again, but Claude waits for an answer in the chat (its first-run screens, folder trust, which login to use, a permission); nothing was typed into it, `message` says what and in which terminal, and `continueResumesWork` says whether Continue (`chats continue <id> --moved`) should tell it to resume its work once answered. |
| `spillover chats check --json` | Notes since when each stopped chat's account has room (in the resume log, so each stop is acted on once) and prints `stoppedChats` (as in `state`) and `due`: `conversationId`, `title`, `cwd` and `targetProfileId` of each chat to continue now. |
| `spillover chats prepare <conversation-id> --json` | For a stopped chat: ends its process if it still runs on another account than the one it continues on, and records the attempt. Prints `conversationId`, `targetProfileId`, `outcome` (`ready`: send the chat a message to continue; or `failed`) and `message`. |
| `spillover chats resume <conversation-id> --json` | For a due stopped chat that runs in a Herdr terminal, with resuming chats and Herdr both on: types the resume message into its terminal. When it runs on another account than the one it continues on, it is ended first and started again in its terminal (or a new Herdr terminal, if its own ended with it) through Spillover's claude, with its history. Prints `conversationId`, `outcome` (`resumed`, `notReachable` when it does not run in a Herdr terminal, `off`, `notDue`, `needsYou` when Claude waits for an answer in the chat, or `failed`) and `message`. The attempt is recorded, so a stop is resumed once; `needsYou` counts as a try, so it is tried again later and `message` is only set the first time. |
| `spillover chats continue <conversation-id> [--moved] --json` | After the person answered Claude's question in a Herdr chat: types the resume message into its terminal (`--moved`: the one for work a move stopped). Types nothing while Claude still waits. Prints `conversationId`, `outcome` (`resumed`, `needsYou`, `notReachable`, `off` or `failed`) and `message`. |
