# Architecture

Spillover is one Swift package with a UI-free core library and three thin executables.

```text
SpilloverCore (library, no UI)
 ├─ spillover          CLI
 ├─ spillover-launch   launcher that runs in place of Claude
 └─ SpilloverApp       menu bar app (SwiftUI)
```

Dependencies point one way: executables depend on the core, never on each other. All rules live in
the core; the executables translate user input into core calls and print or draw the result.

## Single owners

Each concern has exactly one owner. Adding behaviour means extending that owner, not writing a
second implementation elsewhere. `Tests/SpilloverCoreTests/ArchitectureTests.swift` fails when a
second implementation appears.

| Concern | Owner | Enforced by |
| --- | --- | --- |
| Reading the process environment and well-known paths | `Config/SBEnvironment.swift` (`SBEnvironment`, `SBPaths`) | `testOnlyConfigReadsProcessEnvironment` |
| Starting other processes | `Profiles/CommandRunner.swift` (`CommandRunning`) | `testOnlyCommandRunnerStartsProcesses` |
| Replacing the process with Claude (`execve`) | `spillover-launch/main.swift` | `testOnlyTheLauncherExecs` |
| How a profile changes Claude's environment | `Profiles/ProfileEnvironment.swift` | `testOnlyProfileEnvironmentNamesTheConfigVariable` |
| Canonical paths | `Routing/PathNormalizer.swift` | used by every comparison |
| Which folder a route covers | `Routing/RouteTable.swift` | `testOnlyRouteTableMatchesFolders` |
| What a folder's chats run on | `Routing/FolderModels.swift` (`folder-models.json`), applied only by `LaunchPlanner` | `FolderModelsTests` |
| Which tool servers a folder's chats start without | `Routing/FolderServers.swift` (`folder-servers.json`), names from `Profiles/ToolServers.swift`, applied only by `LaunchPlanner` through `Launch/LeftOutServers.swift` | `FolderServersTests`, `scripts/left-out-servers-check.py` (real Claude Code) |
| What the ops bot's chats can use | `McpServer/OpsLimit.swift`, applied by `LaunchPlanner`, checked by `mcp-server --act` | `OpsLimitTests`, `scripts/ops-limit-check.py` (real Claude Code) |
| Which account a folder gets | `Routing/Resolver.swift` | the launcher, CLI and app all call it |
| Owner-only files and atomic writes | `Security/SafeFS.swift` | permission tests |
| Scrubbing text before logs | `Security/Redaction.swift` | `RedactionTests` |
| Editing VS Code settings | `Integrations/JSONCDocument.swift`, `VSCodeInstaller.swift` | `testExecutablesStayThin` |
| Keychain (names only) | `Profiles/KeychainSlot.swift` | `testKeychainIsNeverReadForSecrets` |
| Which account an Auto folder gets | `Routing/AutoPolicy.swift` (policy and `auto.json`), called only by the resolver | `AutoPolicyTests` |
| Moving a conversation's history between accounts | `Sessions/Conversations.swift` (`ConversationStore`) | `ConversationTests` |
| Ending another process (a chat being moved) | `Sessions/SessionControl.swift` | `testOnlySessionControlSignalsProcesses` |
| Which of the owner's Claude accounts a delegated run goes to | `Delegate/ClaudeAccounts.swift` (`delegate/claude-accounts.json`), asked only by `Delegates.delegate` | `ClaudeDelegatesTests` |
| Which gateway process is this home's | `Delegate/GatewayOwner.swift`, asked by `Delegates` before it stops or uses one | `GatewayOwnerTests`, `testOnlyDelegatesStopsAGateway` |
| Keeping tests off the real services, port and processes | `Security/TestRunGuard.swift`, in the command runner and `SessionControl` | `testATestRunCannotReachTheRealServicesPortOrProcesses` |
| Network | none — Spillover makes no requests | `testNoNetworkClients` |

## Registries

- **Profiles** (`profiles.json`, `ProfileStore`): accounts. The *Default* profile is virtual: it means
  "run Claude with `CLAUDE_CONFIG_DIR` unset". It is never written as a path to `~/.claude`, because
  Claude Code derives the Keychain item from a set variable, so an explicit default path would read
  a different, empty login.
- **Routes** (`routes.json`, `RouteStore`): folder → profile. Longest folder prefix wins.
- **Install manifest** (`install-manifest.json`): what was changed in which editor settings, the
  previous value and a hash of the edited file, so uninstall can restore bytes exactly.
- **Statusline chain** (`usage/statusline-chain.json`): each profile's original `statusLine`, so it
  keeps running and can be restored.

Adding a provider (Codex, others) means a new `Provider` case and an environment rule in
`ProfileEnvironment`; the registries and the resolver do not change.

## Launch decision

```text
cwd ──► RouteStore.load()
          missing ─────────────────────────────► unrouted (environment untouched)
          corrupt / insecure ──────────────────► refuse
          loaded ──► RouteTable.match(cwd)
                        none ──────────────────► unrouted
                        route ──► profile exists and its directory exists?
                                    no ────────► refuse
                                    yes ───────► routed: apply ProfileEnvironment, exec real Claude
```

`SPILLOVER_BYPASS=1` skips the decision. Editors call the launcher as `<launcher> <their Claude
binary> <Claude's arguments>`, the way `exec "$@"` runs it: that binary, the exact version the
extension expects, is what runs, and it is not passed on as an argument (Claude would read it as
a prompt, which breaks commands such as `claude edit-chrome-settings --json`). Otherwise
`RealClaudeLocator` finds Claude. Neither ever runs Spillover's own launcher or shim, so a launch
cannot loop. Shared MCP servers are added to chats only; in an editor call, a launch whose first
argument is a word rather than an option is a command.

## Usage

Limits are read the way Claude Code's `/usage` reads them, with no message sent:
`AccountUsageFetcher` runs `claude -p /usage --output-format json --no-session-persistence` with
the account's environment, from Spillover's own `tmp/usage-check` folder. That command is local (no
model request, zero tokens); the CLI asks Anthropic for the account's usage with its own login and
caches the answer in the account's `.claude.json` (`cachedUsageUtilization`). Spillover reads only
that key's percentages and reset times. The app does this at launch, every five minutes, on Refresh
and when the menu bar popover opens after a minute or more.

Readings are tied to the login behind the account. `AccountIdentity` hashes the account and
organization ids Claude keeps in the state file (`oauthAccount`); no token is read. A cache whose
`accountUuid` is not the current login's is ignored (it was fetched before a `/login` to another
account). Each stored reading carries the fingerprint; a reading from another login replaces the
stored one, whatever its time, and that account's history starts again. The app checks the logins
every 30 seconds, hides readings from another login and refreshes limits at once when a login
changes. Two accounts with the same fingerprint hold one login, and Accounts says so.

Every refresh of limits goes through `LimitsRefresh`, which records when it ran, what ran it (the
Mac app, the Linux app, the background refresher or `spillover usage --refresh`) and one word per
account (`refreshed`, `signed-out`, `rate-limited`, `no-reading`, `no-claude`, `failed`) in
`usage/refresh.json` (0600), under a lock (`usage/refresh.lock`) so two refreshers never run at
once. The apps refresh every 3 minutes while they run. On Linux the background refresher, a systemd
user timer (`spillover-usage.timer`, set up by `spillover install` and removed by `spillover
uninstall`), runs `spillover usage --refresh --if-due --by background` every 3 minutes; it does
nothing when anyone refreshed within those 3 minutes, or within 4 when an app did (that app is about
to check again), so it only takes over on a computer with no app running. The Linux app in turn
skips its scheduled check when the background refresher or a command checked within the cadence.
One account failing never stops the others; the journal gets counts only, no account names. The
unit files hold no keys or environment settings. On macOS the app (which the cask always installs)
does the refreshing and opens at login if asked, so no background refresher is installed there.

After an update the copies in `~/.spillover/bin` follow the installed programs
(`Setup.refreshCopies`): the Mac app checks when it starts, and on Linux every `spillover` command run
from the package or from the copy itself does. The launcher does not check, so a chat's start stays quick.

The packaged Linux app (`/usr/bin/spillover-desktop`) turns on Start at login the first time it runs:
an XDG autostart entry (`~/.config/autostart/spillover.desktop`, `Exec=... --hidden`) that starts it
in the tray. The choice is remembered (`~/.spillover/login-start.json`), so an entry turned off in
Setup or in the desktop's startup settings is not put back. `spillover uninstall` removes it.

Optionally, in Terminal chats, Claude Code passes `rate_limits` (5-hour, 7-day, spend limit) to the statusline command on stdin.
`spillover statusline` stores them per profile (`usage/<profile>.json`) and then runs the user's
original statusline with the same input. Profile detection: `SPILLOVER_PROFILE` (set by the
launcher), then `CLAUDE_CONFIG_DIR`, then Default.

`LocalUsageScanner` reads `<profile>/projects/**/*.jsonl`, counting only usage fields, deduplicated
by message id.

## Running sessions

`Sessions/SessionScanner.swift` lists the user's own `claude` processes with `proc_listallpids`,
`proc_pidpath`, `sysctl(KERN_PROCARGS2)` and `proc_pidinfo(PROC_PIDVNODEPATHINFO)`. While parsing a
process's arguments it keeps only the environment variables it needs (`CLAUDE_CONFIG_DIR`,
`SPILLOVER_PROFILE`, the two below, and Herdr's and Orca's terminal and session ids) and the conversation id
(`--resume`, or `--session-id`), and discards the rest. On Linux the same comes from
`/proc/<pid>/cmdline` and `/proc/<pid>/environ`. Each session is compared with today's resolution
of its folder to flag sessions that need moving after a reassignment (in Auto folders, only when
their account ran low). A process with `SPILLOVER_DELEGATE_RUN` set is a delegated run, never a
chat: it is not listed, so it is never moved, resumed or stopped (that variable is read too, and
nothing else of it). A tier chat started on another account than its folder's (a folder set to
*any account*) carries `SPILLOVER_CHAT_ACCOUNT=<account id>`; when that matches the account the chat
runs on, the scanner takes it as that account's chat and never moves or stops it as misplaced.

## Delegated runs on the owner's Claude accounts

`spillover delegate` tries the owner's own signed-in Claude accounts before the gateway's
providers (`Delegate/ClaudeAccounts.swift`). Every account is off until switched on (`delegate
accounts on <name>`, or its switch on the Delegates screen). "Signed in" is the login fingerprint
`AccountIdentity` reads from the account's state file; no credential is read. Each switched-on
account has a cap, default 70% of its limit used. A run goes to the one, of the switched-on accounts
under their cap, with the most limit left (the fullest of its 5-hour and weekly windows, as last
read into `usage/`); at equal room, the one whose `PaceForecast` heads lower. An account with no
reading, a reading taken on another login, at the cap set under Accounts, or close to running out
(`AutoPolicy.isOutOfRoom`) is skipped: an unknown limit is never taken for room. With none left, the
run goes to the providers exactly as before. A read-only run that fails because its account is out of room (its limit, a rate limit, Claude overloaded) moves on to the next account, then to the providers, and stderr names the account skipped (never its id or email); a timeout or a task's own failure returns as it is, and a run with `-w` or `-x` is never run again. A paused delegate refuses every run, as before. A run
with `-m`, the model override, or started from inside a delegated run never takes an account.

The run is `claude -p` with the account's own folder (`ProfileEnvironment`), the tier's Claude model
(`Route.claude`; Quick: Haiku, Standard and Heavy: Sonnet, when unset) and the same tool rules as a
gateway run (read-only unless `-w` or `-x`; a read-only run is also given only the read-only tools,
`--tools`). Not `--bare`, which reads only an API key: instead an empty `--setting-sources` reads no
settings file but Spillover's own (none of the run folder's project or local settings, which could
point the run elsewhere or allow more tools; the login is not a setting), the account's own
`permissions.deny` and `permissions.ask` rules from its `settings.json` go along as `--disallowedTools`
(a file-path rule starting with one `/`, which a settings file reads against its own folder, is
made absolute so it keeps that meaning; one that cannot be, such as a path with `..`, means the
account is not used)
(nothing else from that file; a file that cannot be read means the account is not used for the run,
which goes on to the next account or the providers and says why in stderr),
`--settings delegate/claude-child-settings.json` turns hooks off, `--strict-mcp-config` starts no MCP
server, `--disable-slash-commands` loads no slash commands, and `--no-session-persistence` saves
nothing among the account's chats. Its environment is what a shell needs, the account's folder and
`SPILLOVER_DELEGATE_RUN=1`; no key, token or gateway address. It is not a move and touches no
chat. Each run adds one line to `delegate/claude-runs.jsonl` (time, account id, tier, model, outcome,
seconds; no task text), which `delegate usage`, `delegate accounts`, the Delegates screen and the
MCP read tools (`delegates_status`, `delegate_spend`; account names only) count per account.

A tier folder's chats can start on an account too, by the folder's choice (`accounts` in
`folder-models.json`; `spillover folder model <dir> --accounts own|any|off`, or the *Accounts* chip
beside the folder's model). *own* (the default, and what a folder set before the choice reads as):
the chat starts on the folder's own account when that account is switched on for delegates and
under its cap, on the tier's Claude model. *any*: it starts on the switched-on account under its cap
with the most limit left, picked as for a delegated run; when that is not the folder's account,
`LaunchPlanner` sets that account's folder and `SPILLOVER_CHAT_ACCOUNT`, and the chat's history stays
on that account. *any* is for new chats only: a resumed or continued conversation is never given a
newly picked account; it stays on the account that holds its history (marked as that account's
chat when that is not the folder's) and is otherwise treated as *own*. *off*: folder chats run as before. In every case, a paused delegate, a named model
(`SPILLOVER_MODEL`) or a chat started from inside a delegated run takes no account, and with no
account available the chat goes to the providers as before.

## Herdr terminals

`Integrations/Herdr.swift` is the only code that talks to Herdr (herdr-core), through its `hc`
command: `hc send <terminal> <text>` and, when a chat's terminal ended with it (or its folder's
path holds a quote, a backslash or a control character, which are never typed into a shell),
`hc run --bg --cwd <folder> -- <claude> --resume <id>`, plus `hc get --json <terminal>`, of which
only the program's own status word is read (whether it waits on a question). It never types into a
program waiting on a question (`hc send` refuses one, and Spillover never forces it). Terminals are
listed with `hc ls --json`; when its rows lack the details (hc 0.1.23), with one `terminal.list`
request to `hc connect`, or else one `hc get` per terminal. It is used
only when `hc` is found and the person turned it on (`policy herdr on`). `Sessions/HerdrChats.swift` builds on it: a chat moved to
another account, or stopped by a limit on an account that is now full, is ended at a turn
boundary and started again in its terminal through Spillover's own `claude` (the shim), so the
launcher routes it and hands its history over; then the resume message is typed in. A restarted
chat that waits on one of Claude's questions (see `docs/claude-questions.md`) is reported as
`needsYou` instead, and `chats continue` types the message once the person answered. With Herdr
on, the launcher starts new chats in Herdr terminals with `--session-id <uuid>`, so they can be
found later. Chats in editor panels keep their own ways (macOS: Accessibility), and chats in
neither get the Continue button.

## Files written

All under `~/.spillover` (override with `SPILLOVER_HOME`), directories `0700`, files `0600`,
written atomically:

```text
profiles.json  routes.json  folder-models.json  folder-servers.json  install-manifest.json  prices.json (user-provided)
profiles/<id>/        isolated Claude config directories
bin/                  spillover-launch, spillover
shims/claude          symlink to the launcher (PATH shim)
logs/launch.log       one line per launch decision, no arguments
backups/              editor settings before each edit
usage/                captured limits and the statusline chain
limit-resumes.json    chats stopped by a limit: room since, resumed or why not (one week)
awake.json            when to keep the Mac awake (off unless turned on)
cap-pauses.json       chats paused at an account cap, until they are resumed (one week)
cache/quiet-chats     which transcripts, as they are now, do not end on a limit (hashes and stamps)
cache/usage-*.index   token counters per message, with models and working directories
tmp/                  short-lived Terminal scripts for login
delegate/claude-accounts.json   which Claude accounts delegated runs may use, and their caps
delegate/claude-runs.jsonl      one line per delegated run on a Claude account (no task text)
```


## Work that repeats

Front ends ask for the state every 30 seconds for as long as they run, on computers with thousands
of recent chats. What keeps that cheap, and how old an answer can be:

| Question | What is kept | How old it can be |
| --- | --- | --- |
| Which chats stopped at a limit (`LimitStops`) | `QuietChats`: transcripts that did not end on a limit, by a hash of the path and the file's stamp (device, inode, size, modification and change time). Stopped chats are never kept, and a transcript that could not be read is not taken for quiet. | Not older: every transcript is looked at on every scan, and one written to is read. |
| Which account a folder uses (`RouteStore`) | The parsed routes, in memory, for the files' stamps. Whether the files can be trusted is checked every time. | Not older for any change to the files; a second when a symlink inside a route's path changes. |
| Tokens used (`LocalUsageScanner`) | `UsageIndex`: the counters of every message read so far, and how far each transcript was read. | Not older: what was added since is read first. |

The cache files are only hints. They are written whole and moved into place, so several processes can
use them at once; one that is damaged, or that others can write, is ignored and made again. They hold
no message text, no names of chats and no ids.

The desktop app has two windows but one asker. The main window runs the 30-second round even while it
is hidden, because moving and resuming chats and the login warnings depend on it; the panel runs
nothing while it is closed, gets the main window's last answer when it opens and a new one right
after. A question is never started while the same one is running, and a change is always followed by
a question that started after it. Token totals are counted when the main window is open, at most ten
minutes old. The main window tells an open panel what it knows every round; a panel that hears nothing
for 75 seconds asks for itself. Which of two states is newer goes by when it was asked for, not by the
time of day.

The repeated questions have a time limit (`limits.ts`), several times what a slow one needs. One that
is over it is ended and reaped (`run.rs`), the next round asks again, and both windows say so in one
line until it works. They only read, or save in one step, so nothing is left half done. One that can't
be ended is not started a second time. Commands that change something or that someone waits for have no
limit; `chats resume` is left to finish while the other due chats go on after five minutes.

## Moving a chat to another account

The VS Code extension starts every chat as `claude --resume=<conversation id>`; when a chat's
process has ended, the panel keeps the conversation and its next message starts it again with
`--resume`. Conversation history lives in each account's own config folder. A move therefore:

1. copies the conversation's transcript, its companion folder and its file checkpoints into the
   target account (`ConversationStore.ensure`, newest copy wins, byte for byte);
2. waits until the chat is between turns and has no background work (`ConversationActivity`: the
   last conversational record is a finished assistant reply, the file is quiet, and every
   background subagent or background command the process started has reported back with a task
   notification; they run inside the chat's process and would end with it). With resuming chats
   on, no move waits for that background work, whether Auto or the user started it (see below:
   right after the switch the chat is told to resume its work in its own panel, and it restarts
   its subagents and background commands itself). Without it, a move waits for the work, except
   an automatic one whose account is about to stop working (`AutoPolicy.isNearlyOut`: 98% of a
   limit, or forecast to reach one within 10 minutes). A move waits up to six hours for the
   chat's next pause; a waiting automatic move is dropped when the chat's account has room again;
3. ends that one process (`SessionControl.end`, which re-checks the pid is still the same chat).
   It sends SIGINT, which a chat between turns treats as a clean exit, so the editor shows no
   error; SIGTERM follows only if the process is still running five seconds later;
4. opens nothing in the editor. The panel keeps showing the conversation, and its next message
   starts the process through the launcher, which routes it to the folder's (new) account and
   copies the transcript again if it changed (the ended process appends a final bookkeeping
   record on exit). Opening the folder or a session link is avoided on purpose: VS Code can open a
   second window for a folder that a workspace already holds, and the link goes to whichever
   window is in front.

Auto folders keep one account until it is full (`auto-choices.json`, per assigned folder), so a
window, its chats and the extension's own account check agree and do not switch back and forth.
Open chats move only when their account reaches the threshold; the run-out forecast only steers
which account is picked next.

A folder's route can limit Auto to some accounts (`Route.accounts`; nil means every account, an
empty list means none). `AutoAccounts` reads that choice as it is now: which chosen
accounts can be used, which may receive automatic moves, and the sentences every front end shows.
`Resolver` hands only the usable ones to `AutoPolicy.choose`, so the order, threshold, caps and
organization permission apply on top, and refuses (`noChosenAccounts`) rather than widen the choice.
The choice belongs to the folder: it stays, without effect, while the folder is on one account or
has no route, so going back to Auto does not widen it; only `--accounts all` drops it. Going to Auto
below a limited folder without a choice of its own copies the one above.

`RouteStore` keeps the choices in `auto-accounts.json`, not only in `routes.json`: a version from
before them reads `routes.json` without `accounts` and writes it back so. Both files are written
under the same lock, a choice before the route that needs it, and it is taken away only after the
route. A write cut off in between therefore leaves the folder limited (to the old accounts or the
new ones), never open. `routes.json` keeps a copy, used only when `auto-accounts.json` does not name
the folder. A choices file that can't be read or trusted refuses, like `routes.json`. An older
launcher still starts chats without looking at the choices; `ShellShim.outdatedLauncherNote` finds
one, and `status` and Health show it. The ids of removed accounts that a choice still names are not
given to new accounts.

In a limited folder:

- a kept account outside the choice is dropped from `auto-choices.json`;
- an open chat on another account counts as misplaced even while that account has room, and moves
  like any automatic move: between turns, once a chosen account that may receive it has room;
- a closed chat held by another account, when no chosen account may receive it, is refused
  (`chatOutsideAccounts`) with the steps to continue it; new chats still start;
- a tier's *any account* picks only among the chosen accounts.

The launcher does step 1 on every resumed launch, so reloading a window after reassigning its
folder also moves its chats with their history. No login data is read, copied or changed.

## Resuming chats

With "Resume chats automatically" on (`AutoPolicy.resumeChats`, off by default), Spillover sends
a chat "please resume all work" in its own VS Code panel in two cases:

- after an automatic move that stopped the chat's background work ("The account switched.
  Please resume all work.");
- once a chat stopped on a usage limit can continue ("Your usage limit has reset. Please resume
  all work.").

`LimitStops` finds stopped chats: a main transcript of a chat in a VS Code panel (entrypoint
`claude-vscode`; subagents keep their own transcripts, and agent runs in worktrees use other
entrypoints), changed in the last eight days, whose newest copy across accounts ends on Claude's
`rate_limit` message, ignoring system notes, titles and background task notices. The account the chat would run on next is resolved without recording an
Auto choice (`Resolver.resolve(record: false)`): the account it is on for an assigned folder, or
Auto's pick, which can be another account with room. `LimitStops.roomSince` dates the room from the
account's reading history (the reset of the last reading after the stop that was at the limit, or
the first reading after the stop), and `LimitResumeLog` (`limit-resumes.json`) keeps the earliest
such time per stop. A chat is due `LimitStops.grace` (one minute) after its account has room, and
only for `LimitStops.resumeWindow` (three hours) after that: a chat left stopped longer was left
on purpose and is never typed into. Each stop is acted on once. Sessions and `spillover stopped`
list the stopped chats with when each one resumes, or why it was not.

Claude's extension takes no message from other apps (its `open?prompt=` link only fills the input
box, and not at all for a chat already open) and ignores text placed into its input from outside,
so `ChatSender` (app, Accessibility permission) types it: it turns on VS Code's accessibility
tree (`AXManualAccessibility`), finds the window whose title ends with the folder's name, and in
it the chat panel whose header shows the chat's title (a renamed title, else the generated one).
It refuses unless that panel is idle (Send, not Stop) and its message box is empty (an empty box
reports its placeholder), and waits until the user has not touched the keyboard or mouse for 15
seconds. It then focuses that box through accessibility, checks the focus, and posts the keys
(select all, the message, Return) to VS Code's own process, so VS Code needs no window in front:
the app in front keeps the screen and no key can land in it (a background app cannot bring
another one to the front on current macOS, which is why a first version failed with "could not
be focused"). It checks the text landed and that the box emptied. A chat not open in its window
is opened there by its id first. A failed try is retried twice, two minutes apart; afterwards the
transcript is checked for the message, and failures are reported. Nothing runs out of sight: the chat continues in its own panel and process, through the launcher.

A chat keeps the account its process started on, so a message typed into a chat whose process
still runs on the account that hit the limit would go there and hit the limit again. Before
typing, Spillover looks the chat's process up by its conversation id; when it runs on another
account than the one the chat should continue on, it is ended first (it is between turns), and
the message starts it again through the launcher on that account with its history. A limit hit
within five minutes of a resume counts as a failed try of the same stop
(`LimitResumeLog.afterResume`), so a resume that did not take can never repeat endlessly.

## Folders without an assignment

`AutoPolicy.unassigned` says what a folder without an assignment uses: nil for the normal login
(environment untouched, the default), Auto, or an account. `Resolver` treats such a folder as
assigned to that target (Auto choices are kept per folder); a target that cannot be honoured, such
as a removed account, falls back to the normal login instead of refusing. Switching a folder to
Auto (`AppService.assign`) records the account it uses now as Auto's choice for it, so it stays
there, with its open chats, until that account is full.

## Choosing an account for Auto

`AutoPolicy.choose` keeps a resumed chat on the account holding it while that account is not
full, then the folder's account (`auto-choices.json`) while that one is not full, so chats and
windows do not switch back and forth. When a new account is needed, the one with the most room
wins: of the accounts with room (not full, and not forecast to run out within `runOutMinutes`),
the one whose fullest limit, session or week, is lowest. The preference order in Setup only
breaks ties. With no account left with room, the least used one is taken.

## What the editor shows

The VS Code extension reads a chat's history from the normal login's folder
(`~/.claude/projects`, or its own `CLAUDE_CONFIG_DIR` setting), not from the account the chat
runs on, so a panel reopened after a reload showed the copy left there when the chat last ran on
the normal login. `EditorHistory.sync` keeps that copy current: for each VS Code chat (entrypoint
`claude-vscode`) whose newest copy is on another account, `ConversationStore.ensure` brings it to
the normal login (complete lines; a copy that does not simply continue is backed up; on APFS the
copy is a clone). Chats running on the normal login are skipped, since Claude writes that copy
itself. The app runs it at start for the last eight days and every two minutes for chats
changed in the last fifteen; `spillover sync-history` runs it on demand.

## Account caps

`AutoPolicy.caps` (in `auto.json`) holds, per account, an `AccountCap`: a percentage of the
5-hour and of the weekly window the account may use. `AutoPolicy.capReached` names the window at
its cap. A capped account is full for Auto (`isFull`, `isOutOfRoom`, `isNearlyOut`), so Auto
picks another account and moves open chats off it; when no account has room, one not at a cap is
preferred. For a folder assigned to a capped account the launcher refuses new chats (commands
still run; unassigned folders are untouched), and the app pauses chats running there at their
next pause (`Pausing.swift`: the chat is noted in `cap-pauses.json`, then ended). `CapPauses`
turns those notes into stops for the resume tracker; `LimitStops.roomSince` counts a capped
window as having no room until it resets, so each paused chat is resumed a minute after the
reset. A pause is dropped once someone writes to the chat. A notification marks the moment an
account reaches a cap and offers to move its work to the account with the most room.

## Keeping the Mac awake

`AwakeSchedule` (`awake.json`, off by default; anything unreadable counts as off) says between
which times of day the Mac stays awake; the window may cross midnight, and equal times mean all
day. The app applies it on every refresh with IOKit power assertions (`KeepAwake`): one that
prevents idle system sleep, and one that prevents idle display sleep when "keep the screen on too"
is set. They are held only inside the window and macOS drops them when Spillover quits; `pmset -g
assertions` lists them under Spillover. A closed laptop lid on battery still sleeps.

## Editor and extension lifecycle

| Situation | What happens |
| --- | --- |
| Claude extension updated, window not reloaded | The old extension keeps running in that window. The launcher picks the Claude binary of the calling extension: the editor comes from its parent process (the extension host), the version from `CLAUDE_AGENT_SDK_VERSION`, whose last number matches the extension's (SDK 0.3.310 ↔ 2.1.310). Without it, the newest version the editor has not listed in `.obsolete` wins. |
| Claude extension updated, window reloaded | Chats restart with `--resume`; the launcher routes them by folder and brings their history along. Health re-checks the extension's contract. |
| Extension changes what Spillover relies on | Health reports it, for example a missing wrapper setting (routing stops). Reloading the window always moves chats with their history. |
| VS Code (or Cursor, ...) updated or restarted | The user setting persists; every chat restarts through the launcher on its folder's account, with history. |
| Window closed while a move waits | The chat's process is gone; the move ends as "closed" and the chat continues on the new account, with its history, whenever it is reopened. |
| Window closed and reopened later | Same as reload: resumed through the launcher, on the folder's current account. |
| Several windows on one folder | All of the folder's chats move; each continues in its own panel with its next message. |
| The app is not running | Routing, Auto at chat start and history handoff all happen in the launcher; only live moves and notifications need the app. |
| Editor not connected | Live moves are refused with a pointer to Setup (a restarted chat would not change account). |
| Terminal chats | Not moved automatically; they switch the next time `claude` starts in that folder. |
| Remote windows (SSH, containers) | Not supported: Claude runs on the remote machine, outside Spillover's reach. |
