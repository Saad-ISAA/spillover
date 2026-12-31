# Changelog

## 0.1.35 (2026-12-31)

- A folder's chats can start without tool servers (MCP) you choose. A server that runs on this
  computer is started once for every chat, also when the chat never uses it, and takes memory each
  time. Choose *Leave out tool servers…* in the folder's account menu and tick them, or run
  `spillover folder servers <folder> --leave-out <name,name,...>`. Folders below follow it until they
  get their own choice, and new, resumed and moved chats all follow it. Open chats keep their servers
  until they restart. It is off everywhere until you choose something; your tool servers stay set up,
  and hooks keep working. A server that hooks use says so first. It needs Claude Code
  2.1.195 or newer. When it can't be applied, the chat starts with every server and Health says why.
  Spillover's own MCP servers stay under *MCP*, which now says when your own setup has a server of the
  same name: that one starts while Spillover's is off.

## 0.1.34 (2026-12-31)

- Spillover uses far less processor time and memory on a computer with many chats. The desktop app
  asked for everything twice every 30 seconds, once for each of its two windows, also while both were
  closed. Now one window asks, never starts a question while the same one is still running, and hands
  the answer to the panel when it opens. Token totals are counted only while the window is open.
  Moving and resuming chats, limits and warnings are looked at as often as before.
- `state` and `chats check` no longer read the end of every recent chat each time: they remember which
  chats, as they are now, had not stopped at a limit, and read those written to since. On Linux they
  also no longer look up the owner of every file by name. Folder assignments are read once for a list
  of folders instead of once per folder; a change to them still counts at once. This makes `status`
  and `route list` faster too.
- `usage` keeps what it read in a compact file that it no longer has to decode as a whole, and reads
  long chats piece by piece. The earlier file is taken over by the first run after the update. A chat
  whose file got shorter and then longer again is counted right.
- The desktop app stops a question it repeats that never answers (after 5 minutes; logins 10, token
  totals 45), says so in one line, and asks again. Before, one that hung ended automatic moves and
  resumes without a word. Commands that change something are never cut off; a chat that takes long to
  resume no longer holds up the others.
- The panel asks for itself when the main window is not heard any more, shows at once which chats can
  continue, and keeps updating after the computer's clock was set back.

## 0.1.33 (2026-12-30)

- A folder on Auto can be limited to the accounts you choose, for example the two accounts of one
  organization. Choose *Auto (most room)…* in the folder's account menu and untick the accounts it
  must not use, or run `spillover route set <folder> auto --accounts <id,id,...>` (`all` clears the
  limit). New chats, moves of open chats, resuming after a limit, and a delegate tier's *any
  account* all stay within the chosen accounts there. When all of them are full, chats wait for
  one of them. Open chats on other accounts move when they are idle. Choosing an organization
  account does not allow automatic moves into it: the picker, `route list`, `route which` and
  Health say when a chosen account can't take them, is signed out or was removed. Folders without
  a choice work as before.
- The choice is the folder's until you change it or clear it with `all`: it stays while the folder
  is on one account or has none, and when an account is removed. It has a file of its own, so an
  older Spillover cannot erase it. `status` and Health say when the installed launcher is too old to
  respect it. Plain `route set <subfolder> auto` below a limited folder takes that folder's accounts.
  `route set` prints how to go back to a choice, and refuses `--accounts` without a value and words
  it does not expect. `route list`, `route which` and `route unset` say when a choice is kept, and
  the account picker says where the accounts it ticks come from. Changing a choice names the folders
  below with their own copy of the earlier one, which stay as they are.
- A chat you move to another account stays there, also when the account it left is listed first. A
  move that waits for a chat to be idle stops if its account is no longer among the chosen ones.
- The act server's `set_folder_account` takes the accounts too, always says which ones are in play,
  and its undo restores exactly the earlier choice. `where_am_i` reports the chosen accounts and
  what is wrong with them, without account ids or emails.
- A provider with no key is no longer offered in the delegated agents' model picker; the gateway
  never served it. `spillover delegate gateway check` and the app's Check no longer send a request
  for such a model (which left an "Invalid model name" error in the gateway log): they show it as
  not in the gateway and name the provider that needs a key.
- The ops bot's chats no longer start without their tools on a busy computer. The act server asked
  Orca which bot it was started by with a command that first tries out all of the bot's tools, twice,
  and that could take longer than the 30 seconds a chat waits, or fail. It now uses quick ones. For an
  ops bot set before this version, run `spillover mcp-server ops-bot <bot name>` once more; otherwise
  the first start does the slow check one last time.
- After an update, the copies of `spillover` and `spillover-launch` in `~/.spillover/bin`, which chats,
  editors and MCP servers start, follow by themselves. On Linux they stayed on the old version until
  `spillover install` was run; on a Mac, `spillover` did when `spillover-launch` had not changed.

## 0.1.32 (2026-12-29)

- On Linux, chats stopped by a usage limit now resume by themselves in Orca when Orca is on,
  even with Herdr off. Before, the app only resumed them when Herdr was on.

## 0.1.31 (2026-12-28)

- Delegated runs can go to your own signed-in Claude accounts first. Each account is off until
  you switch it on, under *Claude accounts* on the Delegates screen or with `spillover delegate
  accounts on <name>`, and has a cap (default 70% of its limit used; `delegate accounts cap <name>
  <percent>`). A run goes to the switched-on account under its cap with the most limit left, on the
  tier's Claude model (Quick: Haiku, Standard and Heavy: Sonnet). An account whose limit is not known
  is not used. When no account is left, runs go to your providers as before. A read-only run that stops at an account's limit (or a rate limit, or Claude overloaded) goes on to the next account, then to the providers, and says which account it skipped; paused still means no
  run at all. The command, tiers and flags are the same, and runs stay read-only unless `-w` or
  `-x`. A run on an account reads none of its folder's Claude settings and runs without hooks, MCP
  servers or commands (a read-only one has only the read-only tools), keeps the account's own deny
  and ask rules as forbidden (an account whose settings cannot be read is skipped), saves nothing among that
  account's chats, and is never moved or counted as a move.
- `spillover delegate usage`, `delegate accounts`, the Delegates screen and the MCP tools
  `delegates_status` and `delegate_spend` show runs per account, by name.
- A delegated run (on an account or a provider) is no longer listed among running chats.
- `spillover delegate --help` explains where a run goes (switched-on Claude accounts first, then the
  providers) and lists the `delegate accounts` commands.
- A folder set to a delegate tier chooses whether its chats use your Claude accounts: *Folder's own
  account* (the default, and what folders set earlier read as) starts a chat on the folder's account
  when it is switched on for delegates and under its cap; *Any account with the most limit left*
  starts it on that account, and the chat's history stays there; *Off* leaves folder chats as
  before. Set it with the *Accounts* chip beside the folder's model, or `spillover folder model
  <dir> --accounts own|any|off`. A chat started on another account is never moved as misplaced.
  *Any* applies to new chats: a resumed or continued chat stays on the account that holds it.
- Limits stay fresh on a computer where no Spillover app is running. On Linux, `spillover install`
  now sets up the background refresher (`spillover-usage.timer`), and an earlier one is updated: it
  checks every 3 minutes, the app's cadence, and refreshes only when nothing else has (the app, or
  `spillover usage --refresh`), so limits are never asked for twice. A lock keeps two refreshers
  from running at once. A signed-out or rate-limited account is recorded as such and the others
  still refresh; the journal gets counts only.
- `spillover usage` says when limits were last refreshed, by what, and which accounts did not
  refresh. Setup on Linux shows the same under Background refresh.
- Linux: Start Spillover at login, in Setup > Preferences. The installed package turns it on the
  first time it runs (hidden in the tray); turned off, it stays off. Until now nothing started the
  app after a reboot, so its limits stopped updating. `spillover login-start on|off` does the same.

## 0.1.30 (2026-12-21)

- Linux: on the MCP servers page each server is one row again, with its buttons on the right. A
  box style overrode the row layout and stacked every button in a column.
- The Orca plugin has its own repository, [spillover-orca](https://github.com/Saad-ISAA/spillover-orca),
  and is listed in Orca's plugin marketplace as `saad-isaa.spillover`. Its copy in
  `integrations/orca-plugin` is gone. A copy installed from that folder (`local.spillover`) keeps
  working; uninstall it after installing the listed one, and set its workspace and SSH settings again.

## 0.1.29 (2026-12-17)

- A plugin for the Orca desktop app (`integrations/orca-plugin`): a sidebar panel and a status bar
  item with limits and forecasts, usage per bot and account, moves and resumes, delegate savings
  by day and night, and the delegate gateway's health. It follows the focused workspace: this
  computer when the workspace is certain to be on it, otherwise the computer you picked in the
  plugin's settings (`user@host`), read over SSH, because Orca doesn't tell plugins where a
  workspace is. It always names the computer its numbers are from, and never shows one in place of
  the other. It reads through an Orca terminal that closes after each check, and changes nothing.
- *Folders* is now *Folders & bots*, with three tabs: your folders as before, *Orca bots* and
  *Herdr spaces*. The two new tabs are off until you turn them on; each then lists its bots or
  spaces with the account and model of the folder they run in, which you can change there. A bot
  or space whose folder is not certain shows its name only, and so do bots on another computer,
  whose settings are on that computer. Orca and Herdr are asked only when you open their tab, turn
  it on or press Refresh. The ops bot's folder is no longer offered a delegate tier in the apps.
- Setup's Connections is one line for Herdr and one for Orca. The lists of workspaces, folders and
  bots are gone: accounts are set in Folders & bots. Paths show only when something is not reachable or
  while you change them, and Herdr chats that can move to Orca are in a list you open. The row is
  always there; a tool that is not installed says *not found*, which is no error.
- Fixed: with Herdr's hc 0.1.23, every space was listed as *Other* and no terminal counted as a
  Claude chat. Terminals whose details Herdr does not give are listed as *Unknown*.
- Fixed in the Linux app: "Which account will Claude use here?" kept its old answer after delegates
  were paused or resumed, or the folder's account changed elsewhere.
- Fixed: "Recently opened in VS Code" showed very old folders. VS Code moved its recent list to a
  new place; Spillover reads it there, newest first.
- Fixed on macOS: Setup's Connections said Orca was not reachable while Orca was open. Orca.app's
  own command is named `orca`, and only `orca-ide` was looked for.
- The delegate gateway stays up: it runs as a systemd user service (Linux) or a LaunchAgent (Mac)
  that starts it again whenever it ends, and its launcher restarts it when the port stops
  answering, with growing waits (at most a minute). `spillover delegate gateway install|uninstall`
  sets the service up or removes it; start, stop and restart in the command line and both apps
  drive it. A gateway that already runs is handed over on the next start. Keys stay in the
  owner-only file. `gateway.log` is appended and rotated, with a line and a reason for every start,
  stop and exit; `gateway status` shows uptime and the last restart. A chat in a folder set to a
  tier starts the gateway when it is down, and the log says so when the chat still falls back to a
  Claude model.
- Spillover stops and uses only its own delegate gateway. A run with another home folder (a second
  copy, a test) used to stop any gateway on the port, and sent its own runs to it. Now a gateway is
  this home's only when its command line names this home's delegate folder, checked again before
  every signal. Anything else on the port is left running, gets no chat or task, and is named in the
  error, in `gateway status` and in the log.
- Spillover has its own MCP server (`spillover mcp-server install` gives it to every account's chats),
  so a chat can ask which account a folder uses and why, what is left on each account and when it
  runs out, usage per account and Orca bot, the moves made, and what delegating used. It only
  reads, and never shows chat text, keys or full email addresses. One Orca bot you name
  (`spillover mcp-server ops-bot <name>`) can also act: move a chat, set a folder's account, pause
  delegates and switch an MCP server on or off, each with how to undo it.
- A folder can have its own model (`spillover folder model`, or Model on the Folders page): Claude
  as usual, a Claude model, or a delegate tier, which sends the folder's chats to other providers
  and is asked about first. It covers the folders below it, shows in `spillover status` and
  `where_am_i`, and is off until you set it. Naming an ops bot sets its folder to Claude Haiku
  unless that folder has a model of its own.
- The ops bot can use only Spillover's own tools: no shell, files, web, subagents, browser,
  other MCP servers or anything else Claude offers. `spillover mcp-server --act` serves only
  chats with this limit.
- Spillover's MCP server answers more: `delegates_status` says whether delegating is paused, whether
  the gateway answers, and which folders have a model or a delegate tier; `where_am_i` names the
  computer and its system. Times are local with their zone (`2026-12-16 19:33 +03`), and accounts go
  by name, also as an argument, with a code only where two share one. On a new install with a umask
  of 0002 the server no longer makes the Spillover folder writable to the group.
- A folder's choice of MCP servers holds however the folder is named: through a link, and before it
  exists. On a Mac this failed for folders under `/tmp`, `/var` and `/etc`. Two choices that turn
  out to be for one folder become one, and a server either of them turned off stays off. A moved
  chat in such a folder is no longer asked again whether the folder is trusted.
- Fixed: an Orca bot with tools of its own lost the MCP servers shared through Spillover in its
  terminal chats. It now gets both; only `--strict-mcp-config` keeps the shared ones out.
- Spillover versions running side by side (an app and a command line, say) no longer drop each
  other's MCP servers: what a newer version adds to the list is kept and reaches chats. 0.1.28 and
  older still drop it. A server you remove, and its token, now also leaves the files of folders
  with their own choice of servers.

## 0.1.28 (2026-12-15)

- Connections in Setup (or `spillover connect herdr|orca [--check]`): Spillover finds Herdr and
  Orca, checks them read-only, and shows what it found: Herdr spaces and tabs with their chats, and
  Orca bots, workspaces and chats. It pulls them into its chat lists and routing.
- Move Herdr chats into Orca: an idle chat continues in an Orca terminal, in the same folder and
  the same conversation, and its Herdr tab is removed afterwards. It uses the same move path as
  account moves: it never ends a chat that is working, waiting on you or running background tasks,
  and a lock stops two moves of the same chat. Spillover never types into the conversation. It only
  declines Claude's plugin and auto-mode offers, and it puts the chat back in Herdr, with its
  options and labels, on a trust or account question. Once the chat runs in Orca, the move is
  never undone; a leftover Herdr tab is reported instead.
- MCP servers added for one folder only (`claude mcp add`, Claude's local scope) are listed in
  Accounts, in `spillover status` and with `spillover mcp local`, because they don't reach other
  accounts. `spillover mcp local --share <name>` (or the button) gives one to every account. A
  server with a login moves into Spillover's MCP logins and stays limited to its folders; any other
  server becomes a user-wide server. Spillover asks first, lists every place that changes, refuses
  a name clash, and never prints or copies a server's settings.
- A child process that exits before reading its input can no longer stop the app or the CLI.

## 0.1.27 (2026-12-15)

- Use with Orca: one switch in Setup (or `spillover orca on|off|status`) makes Orca start its
  Claude chats and bots through Spillover, so they get your account routing, shared MCP servers and
  delegates, and turns on Orca's session search over every account's chats. Spillover backs up
  Orca's settings first, writes them only while Orca is stopped, checks that Orca starts again and
  puts the backup back if it doesn't. It waits while an Orca chat is working or waiting on you
  (`--force` goes ahead); a refusal exits 3 when chats are busy and 4 otherwise. `off` restores
  what was there before.
- Orca chats move and resume like other chats: a move ends the idle chat so Orca restarts it on the
  new account with its history, and a resume after a usage limit is typed into the Orca chat. Both
  follow the chat's current conversation after `/clear`, and never reach a process left running on
  the old account.
- A folder in a git worktree with no route of its own follows its main repository's account, so
  Orca's worktrees and any other worktree tool land on the right account. `spillover route which
  --json` says when a route came from the main repository.
- Folders Spillover creates stay owner-only under a permissive umask (0002 on Ubuntu), parents
  included.

## 0.1.26 (2026-12-13)

- A ComfyUI provider lists every model on its server, read on each check, with what each can do:
  usable, a workflow the server offers, not used by delegates (music, 3D), or no workflow. What a
  model does comes from the server's own workflow library, never from its file name.
  `spillover delegate media import-workflow --from-server <server> --template <workflow>` turns
  one of the server's official workflows into a template, so Z-Image, Qwen-Image 2.1, FLUX.2
  Klein, Qwen-Image-Edit and the H3 video modes work without hand-made workflows.
- You choose which models Spillover may run on a server (`spillover delegate media allow|disallow`,
  or the Allow switch in Providers). The rest are listed but never picked, checked or run, so a
  shared GPU box only ever runs the models you meant.
- Image edits: `spillover delegate image "<prompt>" --image IN` goes to the first model in your
  images list that can edit (ComfyUI edit workflows, or Model Studio's qwen-image-3.0-pro and
  wan2.7-image models), and says which it used. The CLAUDE.md block lists the editing models.
- A chat provider may use plain http on this machine or a tailnet, such as a local model swapper.
- Switching a chat's account yourself no longer types "Please resume all work" into it: only an
  automatic move does (resuming after a usage limit is unchanged).
- A chat moved to the Default account keeps the folder trust you gave it on the other account, so
  Claude doesn't ask "Do you trust this folder?" again.
- A chat moved in Herdr keeps its space's name: the new terminal starts before the old one goes.

## 0.1.25 (2026-12-13)

- Overview, Usage and Delegates are redesigned. Overview opens with totals (tokens today and over
  7 days, chats running, work delegated) and ends with a 14-day chart of where the tokens went,
  delegated work included. Usage moves second in the sidebar, gains an "All accounts" view with a
  7, 14 or 30 day range, and a Delegated tab (requests, tokens and failures by model). Delegates
  is split into Routing, Providers, Claude's instructions and Gateway tabs. Charts use colours
  checked for colour-blind readers, with hover readouts and legends, in both apps.
- Delegates make images and video too. `spillover delegate image "<prompt>"` and `spillover
  delegate video "<prompt>"` save the files (in `./generated/` unless `-o` says otherwise) and
  print their paths; `--image` gives an image to edit or a video's first frame. Two kinds of
  provider serve them: Model Studio (its image and video models, through its native API) and
  ComfyUI servers of your own, whose "models" are workflow templates you import
  (`spillover delegate media import-workflow <file> --name <name> --kind image|video --server
  <name>`). Each kind has its own ordered list (`spillover delegate media image set a,b`); the
  first that works is used and one that fails moves last. `spillover delegate media check` checks
  them without making anything. Media models stay out of the gateway and the chat model lists.
  The page has a new tab, Images & video, with both lists and a Try it row; ComfyUI servers have
  their own card under Providers; Usage shows the images and videos made, by model. When a list
  is set, the CLAUDE.md block says how to use the two commands.
- Delegates: each tier now takes several models, in order, by day and at night. Spillover checks
  which of them really answer ("Check models", and every 30 minutes while the app is open). A
  model the gateway quietly replaced with a fallback counts as not working. A run uses the first
  working model, and if its model stops answering mid-way it moves to the next one (read-only
  runs). The block "Let Claude delegate" writes in CLAUDE.md names the working models and is
  rewritten when that changes. The tiles at the top of the page are all one size.
  Command line: `spillover delegate tier heavy a,b --night c,d`, and `spillover delegate gateway
  check` with no model checks every model the gateway serves, six at a time, so the Providers
  tab shows each one's state after one press.
- Usage loads in seconds: each session log is read once and then only for what it added (an index
  under `~/.spillover/cache`). It used to take about a minute with many chats.
- Accounts that share another account's plugins now also have them turned on. Before, each
  account kept its own `settings.json`, so the shared plugins were off. Each chat launch copies
  the plugin switches from the source account (an account Spillover knows, with a settings file
  only you can change); the account's other settings and its own extra plugins stay.
- Moving a chat no longer waits ten minutes when its last step was a command Claude Code ran
  itself, such as `/reload-plugins` or `/usage`.

## 0.1.24 (2026-12-12)

- Delegates, redesigned around what you choose: which model does which kind of work. Three tiers
  (Quick for reading and summaries, Standard for drafts and first reviews, Heavy for multi-file
  work) each take a model, an optional night model and an optional Claude subagent (Haiku,
  Sonnet or Opus) for when the work needs the chat's own context. Claude runs them with
  `spillover delegate --tier quick "<task>"`. "How often" (rarely, balanced, often) sets how
  strongly Claude is told to delegate, and "Show what it adds" shows the exact text the switch
  puts in CLAUDE.md, which now follows your settings as you change them. Spillover warns when
  CLAUDE.md has a delegation section of its own. The page starts with gateway, requests, tokens
  and the model in use; adding a provider is at the top of its section; usage shows the last
  7 days per day and per model. The Overview has a Delegates card.
  Command line: `spillover delegate tier ...`, `spillover delegate frequency ...`,
  `spillover delegate instructions preview`.

## 0.1.23 (2026-12-12)

- Delegates: hand bounded work to models on other providers (Alibaba Cloud Model Studio, or any
  OpenAI- or Anthropic-style endpoint) so it doesn't use up your Claude limits. A new Delegation
  page, and `spillover delegate "<task>"`, run a headless Claude Code agent through a local,
  pinned LiteLLM gateway on 127.0.0.1. The agent is read-only unless you allow edits (`-w`) or
  shell commands (`-x`), and gets only a shell environment and a local gateway key. Provider keys
  are kept in an owner-only file and never shown. Set a default model and an optional cheaper one
  for a night window, see token use per model, and take in an existing LiteLLM gateway folder
  with `spillover delegate import`. "Let Claude delegate" adds a short block to Claude's global
  instructions (`spillover delegate instructions on|off`).

## 0.1.22 (2026-12-12)

- Choose which MCP servers each folder gets. On the Folders page, each folder has an MCP menu next
  to its account: all servers by default, untick the ones its chats don't need. Subfolders follow
  their folder unless they choose for themselves. On the MCP servers page, a server can go to
  every folder (the default) or only to the folders you pick, so a heavy server stays out of
  chats that never use it. Each chat gets a configuration with only its folder's servers.
  Command line: `spillover mcp folder <folder> --only a,b | --none | --reset` and
  `spillover mcp everywhere <name> on|off`.

## 0.1.21 (2026-12-12)

- MCP servers can now take a token instead of a sign-in. Add one with a token on the MCP servers
  page (or `spillover mcp add <name> <url> --token-stdin`); the token is kept in Spillover's
  owner-only files, sent straight to the server, and never shown again. The page now also finds
  servers in every account's settings, user-wide and per folder, and lists the same server once
  with every place it is set up. "Use for every account" moves it in under a name you choose
  (`spillover mcp share <id> --as <name>`) and removes it from each of those places, as the
  account it was set up in. Token entries can move to another computer of yours with
  `spillover mcp export | ssh <computer> spillover mcp import`; the export refuses to print to a
  screen.

## 0.1.20 (2026-12-12)

- MCP servers have their own page in the sidebar (they were in Setup). Each entry now has its own
  sign-in, so one server can be added more than once for several accounts (two Cloudflare
  accounts, say): "Another sign-in" adds it again under a new name. Entries can be renamed
  (`spillover mcp rename <name> <new-name>`); the sign-in moves with them. Sign-ins made with
  0.1.19 move to their entry on their own, without signing in again.

## 0.1.19 (2026-12-12)

- MCP logins: an MCP server can now sign in once for the whole computer instead of once per
  account. Pick it in Setup (or `spillover mcp share <name>` for a server already in your normal
  setup, `spillover mcp add <name> <url>` for a new one), then sign in once
  (`spillover mcp login <name>`). Spillover runs it through mcp-remote (installed at a pinned
  version, without install scripts), keeps the sign-in in `~/.spillover/mcp/auth`, and gives it
  to every chat on every account. Servers with headers are left as they are; Spillover never reads
  a sign-in, only checks that one exists. Before, each account needed its own sign-in.

## 0.1.18 (2026-12-11)

- Accounts: Spillover now notices when an account starts holding another Claude login, for
  example after a sign-in that used whichever account the browser was signed in to. The account
  shows a warning with the old and new login (masked email and organization), a system
  notification says so once, and `spillover doctor` lists it. Choose "It's right" (or run
  `spillover profile login-ok <id>`) to keep the new login; logging the account back in to its
  old login clears the warning on its own. Before, the change was only visible when two accounts
  ended up sharing one login.

## 0.1.17 (2026-12-11)

- Herdr: chats in terminals that stop at a usage limit are now found and resumed once their
  account has room, like chats in the editor panel. Before, only panel chats were looked for.
- Herdr: a new chat started with an option that takes a value, such as
  `claude --permission-mode bypassPermissions` or `claude --model opus`, now gets its id from the
  start like any other, so it can be moved to another account and resumed after a limit. Before,
  the value was read as a prompt and the chat could not be found later.
- Herdr: a chat moved to another account, whose terminal ended with it, now comes back in its own
  tab. The new terminal keeps the ended one's name, its labels (the space and tab a Herdr window
  shows it in) and its keep setting, and claude keeps its permission mode, model and
  skip-permissions options. The ended terminal is removed. Before, the chat restarted unnamed,
  unplaced (so a Herdr window did not show it) and in Claude's default permission mode.

## 0.1.16 (2026-12-09)

- Moving a chat to another account no longer stops at Claude's own questions. The account the chat
  moves to now trusts the chat's folder when the account it came from did, and Claude's "copy this
  conversation to this login?" question is answered by your move itself. Other resumes still ask.
- Herdr: when a moved or resumed chat does wait on a question in Claude (first-run screens, a
  permission, a sign-in), Spillover no longer types into it. It tells you to answer Claude in the
  chat, and `spillover chats continue <id> --json` (or Continue in the desktop app) picks the work
  up afterwards.
- Organization accounts (Team and Enterprise): moving a chat into one now asks first, because the
  organization's admins may be able to read chats moved there. Auto never moves a chat into one
  unless you allow it with `spillover policy org-moves <id> on` or, on Linux, under Accounts.
- Commands that finish at once are no longer sometimes treated as hung for 30 seconds.
- New: `spillover chats move <pid> --confirmed`, `spillover chats continue <id> [--moved] --json`,
  `spillover policy org-moves <id> on|off`; `state --json` and `profile logins --json` report
  organization accounts. The questions Claude asks when a chat changes account are described in
  `docs/claude-questions.md`.

## 0.1.15 (2026-12-09)

- Linux: logging in to an account from the desktop app (or `spillover profile login`) did nothing:
  the terminal showed "Your browser will open" and stopped there. The login now runs in the
  terminal as it should, so its link appears and the browser opens. Logging out had the same
  problem and is fixed too. macOS is unchanged.

## 0.1.14 (2026-12-09)

- Herdr: Spillover can now reach chats that run in Herdr terminals, on macOS and Linux. Turn it on
  under Setup → Herdr (shown when Herdr is installed). With it on, moving a chat to another account
  restarts it in the same terminal with its history, and when resuming chats is on, chats stopped
  by a limit continue by themselves once their account has room, through Herdr and without any
  extra permission. New chats started in a Herdr terminal get a conversation id so Spillover can
  find them later. Off by default; chats elsewhere work as before.
- Linux: the desktop app now checks every account's limits itself, on start and every few minutes,
  like the macOS app, so Overview, the menu and Accounts fill in without the usage timer. The timer
  stays optional for while the app is closed.
- Linux: Setup and Getting started lead with connecting terminals; VS Code and the other editors
  are optional, and their warnings only appear for an editor you connected. Accounts are "logged
  in"; terminals and editors are "connected".
- Linux: "Move open chats automatically" and "Resume chats automatically" are available in Auto.
- Health no longer shows a green check for the Claude extension next to an editor that is not
  connected, and tells you to run `spillover install --shell` for terminals.
- New commands: `spillover usage --refresh --json`, `usage --follow --json`,
  `spillover chats resume <id> --json` and `spillover policy herdr on|off`.

## 0.1.13 (2026-12-09)

- Linux: a desktop app and a `.deb` package. `spillover_0.1.13_amd64.deb` installs the
  `spillover` command, its launcher and Spillover Desktop: a tray icon with the same panel as the
  macOS menu bar, and a window with Overview, Accounts, Folders, Sessions, Usage and Setup. It
  needs Ubuntu 24.04 or Debian 13 or later on x86-64. Install it with
  `sudo apt install ./spillover_0.1.13_amd64.deb`. The package has no install scripts and never
  touches your home folder: connect VS Code, your shell or the usage timer from the app's Setup.
- Moving an open chat to another account and readying chats stopped by a limit now work the same
  on macOS and Linux. On Linux, a stopped chat shows a Continue button; you then send it a message
  yourself.
- New commands for front ends and scripts: `spillover state --json` (everything the app shows in
  one read), `--json` on `usage`, `doctor`, `route which` and the account commands, and
  `spillover chats move`, `chats check` and `chats prepare`.
- macOS: no visible changes. The app now uses the same chat-moving code as the command line. A chat
  that ignores the first request to stop now gets 5 seconds instead of 1 before the move counts as
  failed.

## 0.1.12 (2026-12-09)

- Fixed: MCP servers that need `node`, `npx` or `bun` (for example plugin servers) could stay
  disconnected in every Claude session. Spillover's background usage check started all of your
  MCP servers without your shell's PATH; they failed there, and Claude remembered the failure for
  every other session. The usage check now starts no MCP servers.
- Fixed: after you logged an account in to another Claude login, its limits kept showing the old
  login's usage until the next check. Claude's cache of the old login's usage was read as the new
  one's. Spillover now ties each reading to the login it was taken for: when the login behind an
  account changes, the old readings and history are dropped and limits are read again at once.
- Accounts warns when two accounts are logged in to the same Claude login: they share one set of
  limits, so Auto and caps cannot treat them as separate accounts.
- Linux (preview, build from source): the `spillover` command and its launcher now build and run
  on Linux. Folders get their accounts through a `claude` command first on your PATH, logins are
  found from Claude's credential files, running chats are found through `/proc`, and
  `spillover install --usage-timer` refreshes limits with a systemd user timer. A desktop app and
  a `.deb` package come in a later release. On macOS nothing changes.

## 0.1.11 (2026-11-03)

- Folders: each folder shows the editor it is open in (VS Code, Antigravity) and its account's
  5-hour and weekly use as two small meters.
- Folders without an assignment no longer have to use your normal login: choose the normal
  login, an account, or Auto at the top of Folders.
- Switching a folder to Auto keeps it on the account it uses now; Auto moves it on only when that
  account is full, so its open chats stay where they are.

- Antigravity IDE is supported like VS Code: connect it under Setup and its Claude chats follow
  your folder assignments, move between accounts and are resumed after a limit. Before, chats in
  Antigravity always ran on your normal login, whatever the folder was assigned to.

## 0.1.10 (2026-11-03)

- Fixed: after VS Code restarted, chats that had been running on another account reopened with
  old history ("Idle 3d"), or empty. VS Code shows a chat's history from your normal ~/.claude,
  whichever account the chat runs on, and that copy fell behind. Spillover now keeps it up to
  date: at start for chats of the last eight days, then every two minutes, the same way it copies
  history for a move (an earlier copy that does not simply continue is backed up first).
  `spillover sync-history` does it on demand. Claude itself always had the full history.

## 0.1.9 (2026-10-30)

- Account caps (Accounts → each account → Stop using it at): a share of the week and of the
  5-hour window an account may use, such as 70%. At a cap, Spillover stops using the account
  until that window resets: Auto counts it as full and moves its open chats to the account with
  the most room; folders assigned to it pause their running chats at their next pause and start
  no new ones (the chat panel says why); a notification offers to move the work elsewhere. When
  the window resets, the paused chats are resumed in their own panels a minute later. The
  Overview lists them with when they resume.

- Moving a chat yourself (reassigning its folder, or Move in Sessions) now works like Auto's moves
  when Resume chats automatically is on: it waits only for the chat's current reply, then the
  chat continues on the new account and is told to resume its background work there. Every move
  now waits up to six hours for the chat's next pause instead of giving up after 15 minutes, so a
  chat in a long run of work still moves.

## 0.1.8 (2026-10-30)

- Fixed: in VS Code, Claude in Chrome could not be switched on ("error: unknown option '--json'"),
  and other Claude commands the extension runs could fail the same way. VS Code hands Spillover
  the Claude it wants to run as the first argument; Spillover passed that path on to Claude as an
  argument, where it was read as a prompt. Spillover now runs exactly that Claude, the version
  the extension expects, with only Claude's own arguments, and adds shared MCP servers to chats
  only, never to such commands.

## 0.1.7 (2026-10-29)

- Auto now picks the account with the most room, as it says: the one whose fuller limit (session
  or week) is lowest, so an unused account is used before one near its weekly limit. The order in
  Setup only breaks ties. A folder still keeps its account until that account reaches the
  threshold.
- Fixed: a chat whose process was still running on the account that hit its limit (for example
  after its folder was assigned to another account) was sent "please resume all work" on that
  same account, hit the limit again, and was resumed again every few minutes. Spillover now ends
  such a chat first, so the message starts it on the account with room, and a limit hit right
  after a resume counts as a failed try, so it can no longer repeat.

## 0.1.6 (2026-10-29)

- Keep Mac awake (Setup, off until you turn it on): between the times you choose, every day, the
  Mac does not go to sleep, optionally with its screen on too, so Claude sessions keep running
  through the night and stopped chats can be resumed. The window may cross midnight. Overview and
  Setup say whether it is keeping the Mac awake right now and until when.
- Fixed: resuming a chat after its limit reset failed with "its message box could not be focused"
  when Spillover was in the background (as it is overnight): macOS does not let a background app
  bring VS Code to the front. Spillover now types into the chat without bringing anything to the
  front, so it works while you use other apps or are away, and never takes the screen from you.
  A failed try is retried twice, two minutes apart, and the Overview shows "Retrying".
- The Accessibility permission for resuming chats is checked again every 30 seconds and whenever
  Spillover comes to the front, so its warning clears without a restart, and it explains that
  after an update macOS may need Spillover removed from the Accessibility list and allowed again.

## 0.1.5 (2026-10-29)

- Resume chats automatically (Setup → Auto, off until you turn it on). Spillover types "please
  resume all work" into a chat in its own VS Code panel, and the chat restarts its own subagents
  and background tasks:
  - a minute after a usage limit the chat stopped on resets, in any folder (in an Auto folder,
    as soon as another account has room, with the chat's history copied there);
  - right after Auto moves a chat to another account, so Auto no longer has to wait for the
    chat's background work before moving it.
  The Overview's Auto resume panel shows whether resuming is on and working, and each stopped
  chat with when it resumes (or what happened); Sessions and `spillover stopped` list them too. Spillover only types into
  an idle chat with an empty message box, after you have left the keyboard for a moment, and
  needs the Accessibility permission to do so.

- Fixed: in an Auto folder, a chat you resumed after its account's limit reset was moved to
  another account (and its history copied there) whenever the folder had switched accounts while
  the first one was full. A resumed chat now stays on the account it was on while that account
  has room; the folder's account is used for new chats.

## 0.1.4 (2026-10-28)

- Auto no longer stops a chat's background work (subagents, background commands) when its account
  reaches the threshold: the chat waits until that work is done, then moves at its next pause.
  Only when the account is about to stop working (98% of a limit, or about to run out within 10
  minutes) does a busy chat move anyway; Spillover then says its background work stopped, and
  your next message in that chat continues on the new account.
- Spillover no longer resumes moved chats in a hidden background run. The chat always continues
  in its own VS Code panel, so there is never a second copy of it.

## 0.1.3 (2026-10-28)

- Fixed: after Auto moved a chat that had background work and resumed it on the new account,
  typing in that chat in VS Code started a second copy of it. The copy reported the background
  work as stopped and started it again, so the same subagents ran twice in the same files. While
  a resumed chat is still working, VS Code now shows that it is busy instead of starting it
  again. Sessions lists it as In background, with Take over to stop it and continue in VS Code
  right away, and Spillover tells you when it has finished.

## 0.1.2 (2026-10-28)

- Fixed: with MCP servers shared, every VS Code chat on that account stopped at once with "Claude
  Code process exited with code 1". The editor passes the Claude binary as the first argument, and
  the MCP option placed in front of it read the binary as a second MCP configuration. The option
  now goes after Claude's own arguments, as a single argument. If you turned MCP servers off to
  work around this, turn them on again under Accounts after updating.

## 0.1.1 (2026-10-28)

Fixes for moving chats between accounts.

- Auto no longer cuts off background subagents and background commands when it moves a chat: a
  chat that had background work running is resumed on the new account ("The account switched,
  please resume all work.") so that work restarts there.
- Auto folders keep one account until it reaches the threshold, instead of picking again on every
  launch, so a window and its chats no longer switch back and forth.
- Open chats move only when their account is actually full, not when a limit is merely forecast
  to run out; a pending move is dropped when the account has room again.
- Moving a chat no longer opens a new VS Code window or a second copy of the chat: it stays in its
  panel and its next message continues on the new account.
- Accounts can share your MCP servers (Accounts → Shared from your normal setup → MCP servers):
  Claude reads them from your normal login's settings; Spillover never copies them.
- Limits are picked up within about 30 seconds of Claude saving them.
- Helper processes (the Chrome extension host, plugin runs in temporary folders) are no longer
  listed or moved as chats.

## 0.1.0 (2026-10-27)

First public release.

- Assign each project folder to a Claude subscription. Every Claude session started in that
  folder (VS Code's Claude panel, VS Code's terminal, any other terminal) uses that account.
- Move open VS Code chats to another account with their history, after the current reply.
- Auto folders: new chats start on the account with the most room; open chats move on when an
  account reaches 90% (configurable).
- Session and weekly limits for every account, read the way `/usage` does, with pace forecasts,
  short warnings and optional notifications at 80% and 95%.
- Token totals per day, model and folder from local session logs.
- Running sessions: which chat is on which account, with a move button when one is behind.
- Menu bar popover with every account at a glance; light, dark or system appearance.
- Every change to editor and shell settings is backed up and can be undone in one step.
