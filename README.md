<div align="center">

<img src="docs/icon.png" width="112" height="112" alt="Spillover icon: a full cup pouring into a cup with room">

# Spillover

**Use all your Claude subscriptions at once: one account per folder, window and terminal.**

When one account fills up, your work spills over to the next.

[![Release](https://img.shields.io/github/v/release/Saad-ISAA/spillover?label=release&color=4c8bf5)](https://github.com/Saad-ISAA/spillover/releases/latest)
[![Platforms](https://img.shields.io/badge/platforms-macOS%2014%2B%20%7C%20Linux-555)](#install)
[![License: MIT](https://img.shields.io/badge/license-MIT-2ea44f)](LICENSE)
[![No telemetry](https://img.shields.io/badge/telemetry-none-2ea44f)](#privacy-and-security)

[Features](#features) · [Install](#install) · [Quick start](#quick-start) · [How it works](#how-it-works) · [Command line](#command-line) · [FAQ](#faq)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/overview-dark.png">
  <img src="docs/screenshots/overview-light.png" width="860" alt="Spillover's Overview: every account's session and week limits, a pace forecast and the account with the most room">
</picture>

</div>

## Why Spillover

You pay for more than one Claude subscription, say *Work* and *Personal*. Claude Code keeps one
login per machine, so switching accounts in one window switches it everywhere, and when an account
hits its limit your chats stop.

Spillover gives each project folder its own account. Every Claude chat started in that folder, in
the VS Code panel or in any terminal, uses it, while other windows keep theirs. With **Auto**, chats
start on the account with the most room and move on, history and all, when an account fills up.

<table>
<tr>
<td width="33%" valign="top">

**📁 An account per folder**<br>
Assign folders once. Every launch path follows: the editor panel, its terminal, any terminal.

</td>
<td width="33%" valign="top">

**🔀 Auto spill-over**<br>
New chats go where there is room; open chats move on at 90% and resume after a limit.

</td>
<td width="33%" valign="top">

**📊 Limits at a glance**<br>
5-hour and weekly use for every account, pace forecasts and alerts, in the menu bar or tray.

</td>
</tr>
<tr>
<td valign="top">

**🔌 MCP servers once per machine**<br>
Sign in or add a token once, for every account, and pick which folders get each server.

</td>
<td valign="top">

**🖥️ macOS and Linux**<br>
A menu bar app on the Mac, a tray app and `.deb` on Linux, and one CLI for both.

</td>
<td valign="top">

**🔒 Safe by design**<br>
Never touches a Claude login token. Every change is backed up and undone in one click.

</td>
</tr>
</table>

## Features

### Accounts and folders

- Assign each folder to an account; the most specific assignment wins.
- Works in the Claude panel of VS Code, Cursor, Antigravity and other VS Code family editors, in their terminals, and in iTerm, Ghostty, Terminal or any Linux terminal.
- Folders you never assigned use your normal login, one account, or Auto, as you choose.
- New accounts can reuse your normal setup (settings, commands, agents, plugins, hooks, MCP servers) while logins and history stay separate.
- Existing `CLAUDE_CONFIG_DIR` folders can be adopted as accounts, logins included.
- Warns when an account suddenly holds another Claude login, or when two accounts share one.
- Fails closed: if an assignment can't be honoured, Claude refuses to start instead of quietly using another subscription.
- Give a folder its own **model**: a Claude model, or models on other providers through the delegate gateway ([below](#a-folders-model)).

#### A folder's model

By default Claude picks the model of a chat as usual. A folder can have its own, for every chat started in it or in a folder below it (the nearest folder that has a setting wins, and a Git worktree follows its repository, as with accounts):

```bash
spillover folder model ~/Code/site                    # what is set, on which folder, and what a chat started now runs on
spillover folder model ~/Code/site haiku              # or sonnet, opus
spillover folder model ~/Code/site usual              # Claude as usual here, whatever the folders above say
spillover folder model ~/Code/site --tier quick       # or standard, heavy: other providers' models
spillover folder model ~/Code/site --reset            # follow the folders above again
```

The same choice is on the Folders & bots page, and `spillover status` shows it. Its *Orca bots* and
*Herdr spaces* tabs, off until you turn them on, show the same two settings for the folder each bot
or space runs in.

- **A tier sends the folder's chats to other providers.** The chat itself, with the code and files it reads, goes to the models you picked for that tier in Delegates (the night model at night) instead of to Claude. Spillover says so and asks before it sets one. Nothing turns a tier on by itself. While delegating is paused, or when the gateway doesn't answer, the chat starts on the tier's Claude model, on the folder's account, and the launch log says so.
- A Claude model uses the folder's account as before and has nothing to do with the gateway. The account still comes from the folder's account setting, and its caps still apply, also to a tier folder.
- It applies to every chat, resumed and moved ones and `claude -p` runs included, but not to commands such as `claude auth`, and not when Spillover is bypassed. It wins over a `--model` given in the command. Inside the chat `/model` still changes the model until the chat is started again.
- Chats already open keep their model until they restart. A chat that ran on a tier and is resumed after the setting is gone goes back to your usual Claude model; one that ran on a pinned Claude model stays on it until you use `/model`. A conversation picked from `claude --resume` without an id keeps the model it had; use `/model` if that one is not available.
- The setting is in `~/.spillover/folder-models.json` (owner-only). If that file can't be read or trusted, every folder runs Claude as usual, and Health says so.

#### A folder's tool servers

Claude Code starts every tool server (MCP) you set up again for each chat, and each one that runs on
your computer takes memory, also in chats that never use it. A folder can leave out the ones its
chats don't need. Tick them in *Leave out tool servers…* in the folder's account menu, or:

```bash
spillover folder servers ~/Code/site                          # the servers here, and which are left out
spillover folder servers ~/Code/site --leave-out maps,charts  # start chats without these two
spillover folder servers ~/Code/site --none                   # every server here, whatever the folders above say
spillover folder servers ~/Code/site --reset                  # follow the folders above again
```

- Nothing is left out until you choose it. The nearest folder with a choice counts, for new, resumed and moved chats. Open chats keep their servers until they restart.
- Your tool servers stay set up. Hooks keep working, but one that uses a left-out server's tools won't find them: Spillover warns when a hook names the server or its plugin has hooks.
- It adds the names to the `deniedMcpServers` of the settings the chat starts with, and keeps every setting already passed there. It needs Claude Code 2.1.195 or newer. When it can't be done safely, the chat starts with every server and Health says why.
- Spillover's own MCP servers are not in this list: which of those a folder gets is chosen under *MCP* (`spillover mcp folder`). When your own setup has a server of the same name, chats start yours while Spillover's is off, and both places say so.
- A settings file given with `--settings` is copied, owner-only, for as long as its chat runs. No copy is made when the file may hold a key.
- The setting is in `~/.spillover/folder-servers.json` (owner-only, names only).

### Auto, caps and resuming

- **Auto** starts each chat on the account with the most room and moves open chats on at a threshold (90% by default).
- **Auto with only some accounts:** untick the others in the folder's account menu (*Auto (most room)…*), or run `spillover route set <folder> auto --accounts <id,id,...>`. Auto never uses another account in that folder, even when the chosen ones are full. Moving chats into an organization account still needs your permission, under Accounts.
- Chats with background work (subagents, background commands) finish it before they move.
- **Account caps** stop using an account at a share of its week or 5-hour window, such as 70%.
- **Resume after limits** (opt-in): chats stopped by a limit continue by themselves once there is room.
- Organization accounts (Team, Enterprise) ask before a chat is moved into them.
- **Keep Mac awake** (opt-in) between the hours you choose, so overnight work keeps running.

### Chats and usage

- Move an open chat to another account with its history, in the same panel or terminal.
- **Sessions** lists every running chat, its account, and the ones left on an old account.
- 5-hour and weekly limits checked the way `/usage` does (no message sent), with pace forecasts and notifications at 80% and 95%.
- Token totals per day, model and folder from local logs, with optional cost estimates from your own price list.

### MCP servers

- Set up an MCP server **once for the machine**: every chat on every account gets it.
- Choose **which servers each folder gets** from the Folders & bots page, next to its account: all by default, so heavy servers stay out of chats that never use them.
- Browser sign-ins happen once, through a pinned [mcp-remote](https://www.npmjs.com/package/mcp-remote); Spillover only checks that a sign-in exists.
- Servers that take a token keep it in an owner-only file, never shown again.
- Add a server several times for several accounts on it, and rename entries freely.
- Finds servers already set up in any account or folder and moves them in under the name you pick.
- Copy token entries to your other machine with `spillover mcp export | ssh <machine> spillover mcp import`.

#### MCP scopes

Claude Code keeps MCP servers in three scopes:

| Scope | Where Claude keeps it | Who gets it |
| --- | --- | --- |
| user (`claude mcp add -s user`) | top-level `mcpServers` in `~/.claude.json` | every folder; with **Share MCP servers** on, every account too |
| local (`claude mcp add`, the default) | `projects["<folder>"].mcpServers` in `~/.claude.json` | that folder, in your normal setup only |
| project (`.mcp.json` in the repository) | the repository | everyone who opens it, on every account |

Sharing MCP servers hands an account your user-scope servers only, so a local server never reaches another account, even in its own folder. Spillover lists these servers by name, folder and kind (never their commands, addresses or keys) in `spillover status`, on the Accounts page and on the MCP servers page:

```bash
spillover mcp local                          # folder-only servers of your normal setup
spillover mcp local --share notes            # give one to every account (asks first; --yes skips the question)
spillover mcp local --share notes --folder ~/Code/site   # when several folders set that name
```

An http server Spillover can sign in once moves into its MCP servers and still goes only to that folder. Any other server (a command, say) moves to the user scope with Claude's own `claude mcp add-json -s user` (the entry goes on standard input, never in the command line) and `claude mcp remove -s local`, so it then loads in every folder. Spillover refuses when a user-scope server already has the name.

#### Spillover's own MCP server

`spillover mcp-server` is an MCP server (stdio) that lets a chat ask Spillover about itself. It answers from the same data as `spillover state --json`, `spillover usage --json`, the launch log and `spillover delegate usage`:

| Tool | What it answers |
| --- | --- |
| `where_am_i` | which computer this is (its name, Linux or macOS, and the version); which account the chat's folder (or a given folder) uses and why, which accounts Auto is limited to there and what is wrong with them, which model its chats run on and where that is set, what is left on that account's limits, when they reset, and the chats running there |
| `usage` | tokens per account and per Orca bot (a bot's chats run in its folder) over 1-90 days |
| `limit_forecast` | per account and window: used, left, burn rate, when the limit is reached at that rate or what is used at the reset, and how that is computed |
| `moves_timeline` | moves between accounts, Herdr-to-Orca moves, limit stops, resumes and cap refusals, newest first (`limit`, `since`) |
| `delegates_status` | whether delegating is running or paused, whether the gateway is up and answering, and which folders have a model or a delegate tier set, and what each is (it only looks, and starts or stops nothing) |
| `delegate_spend` | delegated calls and tokens, split into the day and night windows, per model |

No answer carries chat text or titles, a full email address, a token, a key or an MCP server's entry. Accounts go by their name, and tools that take an account accept it. Only where a name does not tell (two accounts share it) a code follows, `acct-` and a keyed hash (the key is made once per install in `~/.spillover/mcp-server.key`). Times are the computer's local time with its zone, such as `2026-12-16 19:33 +03`.

```bash
spillover mcp-server install            # every account's chats get the read-only server (--remove takes it out)
spillover mcp-server status             # installed or not, and the ops bot
spillover mcp-server call limit_forecast   # run one read tool in the terminal
```

**Act tools for one bot.** `spillover mcp-server --act --bot <name>` adds `move_chat`, `move_chat_to_orca`, `set_folder_account`, `pause_delegates` and `switch_mcp_server`. Each goes through the same code as its CLI command and says how to undo it. `set_folder_account` can limit Auto to some accounts, and its undo restores the earlier ones. There are no sign-in, account, key or secret tools. The act server starts only for the bot set as the **ops bot**:

```bash
spillover mcp-server ops-bot "Ops Bot"  # prints the exact `orca bot tools add …` line to run
```

Before it starts, the server checks four things: the chat has the limit described below, the ops bot is set, `--bot` names it, and Orca confirms that the chat which started the server belongs to that bot. Orca's own command answers from the chat's session, not from the folder or anything in a config, and the bot must be the very one you set, not a new one with its name. So a copied config in another bot's tools, or a run from a terminal, gets no act tools.

**The ops bot can use only Spillover's tools.** Every chat that starts in its folder, resumed and moved ones too, has the tools of its own act server and nothing else: no shell, files, web, subagents, browser, memory, other MCP servers or anything else Claude offers, whatever the account, a plugin or Orca adds, and also with permissions skipped. Calls to anything else are refused. The act server serves only chats that run with this limit, so after naming the ops bot, or updating from a version without the limit, restart its open chats. A chat started with `SPILLOVER_BYPASS=1` is not limited and gets no act tools.

The ops bot answers in its own chat. It can't reply to other agents, update its items in Orca or write its memory, since those need a shell or files. Instructions in its folder and account (`CLAUDE.md`) are still read, hooks of the account and its plugins still run, and commands you type, such as `/compact`, still work. The limit needs the act server to be named `spillover-ops`, as in the line above, and a chat there can't be started with `--tools`.

Setting the ops bot also sets its folder to Claude Haiku, on the folder's own account, unless that folder already has a [model](#a-folders-model) of its own. Change it like any folder's. `ops-bot --clear` takes back the Haiku setting only if it is still the one the ops bot brought.

#### Spillover in Orca's sidebar

[A plugin for the Orca desktop app](https://github.com/Saad-ISAA/spillover-orca) shows the same answers in a panel and the status bar: limits and forecasts, usage per bot and account, moves and resumes, delegate savings and the health of the delegate gateway. It follows the workspace you have focused: that computer's own Spillover, or the one on another computer you pick. The panel only reads. Install it from Orca's plugin marketplace (Settings → Plugins, *Spillover*) or with `orca plugin install saad-isaa.spillover`.

### Delegates

- Hand bounded work (a first-pass review, a sweep through a big tree, drafting tests) to models on **other providers**, such as Alibaba Cloud Model Studio, so it doesn't use up your Claude limits.
- A headless Claude Code agent runs the task through a local, pinned [LiteLLM](https://github.com/BerriAI/litellm) gateway on `127.0.0.1`; it is read-only unless you allow edits or shell commands.
- Provider keys stay in an owner-only file; the agent gets only a shell environment and a local gateway key.
- **Pick a model per kind of work**: Quick (reading, summaries), Standard (drafts, first reviews) and Heavy (multi-file work), each with an optional night model and an optional Claude subagent (Haiku, Sonnet or Opus) for work that needs the chat's context.
- One switch adds a short block to Claude's global instructions, with a preview of the exact text and a "how often" setting (rarely, balanced, often); it follows your settings as you change them.
- Requests and tokens per day and per model, on the page and as a card on the Overview.
- `spillover delegate pause` refuses every delegated run (chat models, images and video) until `spillover delegate resume`; the gateway, settings and keys stay as they are.
- The gateway runs as a service of your login (a systemd user unit on Linux, a LaunchAgent on a Mac), so it comes back after a crash, a kill or a new login, and is restarted when its port stops answering. `spillover delegate gateway install|uninstall` sets the service up or takes it away; `start`, `stop` and `restart` drive it, and a gateway started by an earlier version is handed over on the next start. `status` shows how long it has been up and why it last restarted; `gateway.log` in `~/.spillover/delegate` keeps every start, stop and exit. The service file holds no keys: its launcher reads them from the owner-only file. On Linux a service of your login ends when you log out, unless lingering is on (`loginctl enable-linger`). Where there is no systemd user session or launchd the gateway starts detached, and `status` says so. Spillover only ever stops or uses the gateway of its own home folder: when another home's gateway (or any other program) has the port, it leaves that running, sends no chat or task there and says whose it is.
- **Images and video** too: `spillover delegate image "<prompt>"` and `spillover delegate video "<prompt>"` use Model Studio's image and video models or a ComfyUI server of your own (each workflow you import is a model), and save the files where Claude can look at them.

### Herdr terminals

- Reaches Claude chats running in Herdr terminals, on macOS and Linux.
- Moves them between accounts and resumes them after a limit, like editor chats.
- A moved chat whose terminal ended comes back in its own tab, with its name and place.
- Never types into a chat that is waiting on a question; it tells you instead.

### Linux

- A `.deb` with the `spillover` command, its launcher and **Spillover Desktop**, a tray app with the same pages.
- Terminal-first: a `claude` command first on your `PATH` does the routing; editors are optional.
- Limit checks, Auto moves, resuming, logins and desktop notifications, like on the Mac.

### On the roadmap

- Start new chats on another provider when every Claude account is full.
- Codex and other coding tools.

<details>
<summary><b>📸 More screenshots</b></summary>
<br>

<p align="center">
  <img src="docs/screenshots/popover-light.png" width="280" alt="Menu bar popover in light mode: one tile per account with session and week rings, and a pace chart">
  &nbsp;
  <img src="docs/screenshots/popover-dark.png" width="280" alt="Menu bar popover in dark mode">
</p>

| Accounts | Folders |
| --- | --- |
| ![Accounts: each Claude login with its limits and assigned folders](docs/screenshots/accounts-light.png) | ![Folders: each project folder and the account it uses](docs/screenshots/folders-light.png) |
| **Sessions** | **Usage** |
| ![Sessions: every running chat and its account, with a move button for one on an old account](docs/screenshots/sessions-dark.png) | ![Usage: tokens per day for every account, by model and by folder, and delegated work](docs/screenshots/usage-light.png) |
| **MCP servers** | |
| ![MCP servers: servers set up once for every account, each for every folder or only chosen ones](docs/screenshots/mcp-light.png) | ![Delegates: each kind of work with its models by day and at night, which models answer, and images and video](docs/screenshots/delegates-light.png) |

All screenshots use made-up sample data (`scripts/seed-demo.swift`).

</details>

## Install

### macOS

Needs macOS 14 (Sonoma) or later, Apple silicon or Intel.

**Homebrew** (also puts `spillover` on your `PATH`):

```sh
brew install --cask saad-isaa/spillover/spillover
```

**Or download** `Spillover-x.y.z.dmg` from the [latest release](https://github.com/Saad-ISAA/spillover/releases/latest), open it and drag Spillover onto Applications. Checksums are in `SHA256SUMS`.

> [!NOTE]
> Builds are not signed with a Developer ID yet. If macOS blocks the first launch, choose
> **System Settings → Privacy & Security → Open Anyway** once.

### Linux

Build the `.deb` (needs Swift, Rust and Node.js) and install it:

```sh
git clone https://github.com/Saad-ISAA/spillover.git && cd spillover
scripts/build-deb.sh
sudo apt install ./dist/spillover_*_amd64.deb
spillover install --shell        # route `claude` in your terminals
```

<details>
<summary><b>Build the Mac app from source</b></summary>

Needs Xcode or the Xcode Command Line Tools; no Apple developer account.

```sh
git clone https://github.com/Saad-ISAA/spillover.git && cd spillover
scripts/build-app.sh
cp -R dist/Spillover.app /Applications/ && open /Applications/Spillover.app
```

</details>

<details>
<summary><b>Uninstall</b></summary>

In Spillover, choose **Setup → Undo all changes** first, so your editor and shell settings go back
to how they were. Then quit Spillover from its menu and delete the app (or
`brew uninstall --cask spillover`, or `sudo apt remove spillover`). Your accounts stay in
`~/.spillover`; delete that folder if you no longer need them.

</details>

## Quick start

1. **Accounts → Add account.** Name it, pick what to reuse from your normal setup, and log in with the official `claude auth login`. Repeat for each subscription.
2. **Folders & bots → Assign a folder.** Pick a folder and its account (or Auto), and which MCP servers it gets.
3. **Setup → Connect** your editor and/or terminals, then start a new Claude chat.
4. Optional: **Setup → Auto** to move and resume chats automatically, and **MCP servers** to share servers with every account.

## How it works

Claude Code reads its configuration, including which login to use, from `CLAUDE_CONFIG_DIR`. Each
Spillover account is simply its own config directory with its own login.

The Claude Code extension can run a wrapper instead of Claude (`claudeCode.claudeProcessWrapper`),
and terminals find a `claude` command first on your `PATH`. Both point at Spillover's small
launcher, which looks at the chat's folder, picks its account, and hands over to the real Claude:

```text
VS Code Claude panel ─┐
editor terminal ──────┼─► spillover-launch ──► which account owns this folder? ──► real claude
any other terminal ───┘                          (the routes you set in the app)     on that account
```

- A folder's account applies to everything inside it.
- Folders you never assigned behave exactly as before.
- Changes apply to **new** chats; an open chat keeps its account until it moves.
- Emergency override: `SPILLOVER_BYPASS=1`.

<details>
<summary><b>What Spillover changes on your machine</b></summary>
<br>

| Where | What | Undo |
| --- | --- | --- |
| `~/.spillover/` | Its own state: accounts, folder assignments, launcher, logs, backups, MCP servers | delete the folder |
| VS Code user `settings.json` | one key, `claudeCode.claudeProcessWrapper` (backup kept) | Setup → Disconnect |
| `~/.zshrc` (macOS), `~/.bashrc` (Linux) | a marked block putting `~/.spillover/shims` first on `PATH` (only with Terminals on) | Setup → Terminals off |
| An account's Claude `settings.json` | `statusLine` set to Spillover's usage recorder; your own statusline still runs (only with Live limits on) | Usage → Live limits off |

**Setup → Undo all changes** reverts every row in one step. Accounts, logins and assignments are kept.

</details>

<details>
<summary><b>How usage and limits are read</b></summary>
<br>

Every few minutes Spillover runs `claude -p /usage` for each account (a local command that uses no
tokens) and reads the usage Claude caches in the account's `.claude.json`. It never reads your
login. Optionally, *Usage → Live limits in Terminal chats* records limits after every reply through
Claude's statusline.

Token totals come from each account's local session logs; only the usage counters, model and folder
of each reply are read. To see estimated cost, add your own `~/.spillover/prices.json` (USD per
million tokens, keys match model ids by prefix):

```json
{ "models": { "claude-opus": { "input": 15, "output": 75, "cacheWrite": 18.75, "cacheRead": 1.5 } } }
```

</details>

## Command line

Everything in the app is also in the `spillover` CLI (`~/.spillover/bin/spillover`), with `--json`
output for scripts:

```sh
spillover status                     # accounts, logins, limits, assignments, setup
spillover route which ~/Code/app     # which account would Claude use here?
spillover sessions                   # running chats and their accounts
spillover stopped                    # chats stopped by a limit, and when each resumes
spillover mcp list                   # MCP servers given to every account
spillover mcp folder ~/Code/app      # which MCP servers chats in that folder get
spillover mcp local                  # MCP servers your normal setup sets for one folder only
spillover delegate "summarise src/"  # run a task on a switched-on Claude account, else another provider's model
spillover delegate accounts          # which of your Claude accounts delegated runs may use
spillover delegate image "a red kite" # make an image there; prints the saved file's path
spillover doctor                     # read-only health checks
spillover help                       # everything else
```

## FAQ

<details>
<summary><b>Does Spillover read or store my Claude login?</b></summary>
<br>
No. Each account's login is created and kept by Claude Code itself (in the Keychain on macOS).
Spillover only sets which config directory a chat uses and opens the official login commands.
</details>

<details>
<summary><b>What happens to a chat that is already open when I reassign its folder?</b></summary>
<br>
It keeps its account until it moves. Sessions shows it as on an old account, with a button to
move it, history included, after its current reply. With Auto, this happens by itself.
</details>

<details>
<summary><b>Does it work over SSH, in containers or WSL?</b></summary>
<br>
Remote development runs Claude on the remote machine, outside the local Spillover's reach. On a
remote Linux machine, install the Linux build there.
</details>

<details>
<summary><b>Why does the Claude panel show "Auth method: Not specified"?</b></summary>
<br>
Routed chats show that in the panel's Account & Usage view. The account, plan and usage shown are
correct.
</details>

<details>
<summary><b>macOS stopped resuming chats after an update</b></summary>
<br>
Resuming chats types into VS Code through the Accessibility permission. Until builds are signed,
macOS may keep showing Spillover as allowed while ignoring it after an update: remove it from
<b>Privacy & Security → Accessibility</b> with <b>–</b> and allow it again.
</details>

## Privacy and security

No access to Claude login tokens, owner-only files, fail-closed routing, no network requests of its
own (limits are read through the official Claude CLI), no telemetry, and every change reversible.
See [SECURITY.md](SECURITY.md) and the [threat model](docs/threat-model.md).

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) and
[docs/development.md](docs/development.md) to build and test, and the [CHANGELOG](CHANGELOG.md)
for what changed in each release.

## License

MIT. See [LICENSE](LICENSE).

<sub>Spillover is an independent project, not affiliated with or endorsed by Anthropic. Claude and
Claude Code are trademarks of Anthropic.</sub>
