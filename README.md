<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Spillover icon: a full cup pouring into a cup with room">
</p>

<h1 align="center">Spillover</h1>

**One Claude subscription per folder, window and terminal — on the same Mac.**

You have more than one Claude subscription (say, *Work* and *Personal*). Claude Code keeps one login per machine, so switching accounts in one VS Code window switches it everywhere. Spillover fixes that: assign each project folder to an account, and every new Claude session in that folder — in the VS Code Claude panel, in VS Code's terminal, or in any other terminal — uses that account. Other windows keep theirs.

It lives in the menu bar and also shows each account's session and weekly limits. Closing its window, or quitting it from the Dock, keeps it running in the menu bar; choose **Quit Spillover** in its menu (or press Option-Command-Q) to quit completely.

- **Per-folder accounts** in a single, normal VS Code. No extra VS Code instances, no profile juggling.
- **Every launch path**: the Claude Code panel in VS Code, Antigravity, Cursor and other VS Code family editors, `claude` in their terminals, iTerm, Ghostty, Terminal.
- **Move open chats**: switch a VS Code window to another account and its chats move with their history, each after its current reply.
- **Folders**: each folder shows its account, that account's 5-hour and weekly use, and the editor it is open in; folders without an assignment use your normal login, an account or Auto, as you choose.
- **Auto**: folders set to Auto start each chat on the account with the most room and move chats on when an account reaches its threshold (90% by default); a resumed chat stays on its account while that account has room.
- **Resume after limits** (opt-in): chats stopped by a usage limit continue on their own, in their own VS Code panel, a minute after their account has room again, and chats Auto moves pick their background work back up on the new account. The Overview shows what will resume and when.
- **Account caps**: set how far each account may go, say 70% of the week or of the 5-hour window. At a cap Spillover stops using it until that window resets: Auto picks another account, folders assigned to it pause their chats, and the chats resume on their own after the reset.
- **Keep Mac awake** (opt-in): between the times you choose (say 22:00 to 08:00), the Mac does not go to sleep, so Claude sessions keep running through the night.
- **Shared setup**: new accounts can reuse your skills, agents, commands, plugins, hooks and MCP servers; logins, history and sessions stay separate per account.
- **Usage at a glance**: 5-hour and weekly limits for every account, checked every few minutes the way `/usage` does (no message sent), pace forecasts, and token totals from local session logs. Optional notifications at 80% and 95%.
- **Live sessions**: every running Claude chat, which account it is on, and which ones still use an old account after you reassigned their folder.
- **Light, dark or system** appearance, in the window and the menu bar.
- **Safe by design**: it never reads, copies or stores a login token; every change to your editor or shell is backed up and can be undone with one button.
- **Free and open source** (MIT). No account, no telemetry, no network requests of its own.

> Status: early (0.1). macOS 14+ and Linux (Ubuntu/Debian, `.deb`). Claude Code first; Codex and other tools are planned.

## Features

Everything Spillover does today, one line each.

**Accounts and folders**

- Assign each project folder to a Claude subscription; every new chat in that folder uses it. The most specific assignment wins.
- Works from every launch path: the Claude panel in VS Code, Antigravity, Cursor and other VS Code family editors, `claude` in their terminals, and any other terminal.
- Folders you did not assign use your normal login, one account, or Auto, as you choose.
- Each folder shows the editor it is open in and its account's 5-hour and weekly use.
- Existing `CLAUDE_CONFIG_DIR` folders can be adopted as accounts, keeping their logins.
- New accounts can reuse your normal setup (settings, commands, agents, plugins, hooks, MCP servers) while logins, history and sessions stay separate.
- Warns when an account starts holding another Claude login (for example after a browser sign-in picked the wrong one), with the old and new login masked.
- Warns when two accounts are logged in to the same Claude login, since they share one set of limits.
- Organization accounts (Team, Enterprise) ask before a chat is moved into them; Auto never moves chats there unless you allow it.
- Fails closed: if an assignment can't be honoured, Claude refuses to start in that folder instead of quietly using another subscription.

**Auto, caps and limits**

- Auto starts each chat on the account with the most room and moves open chats on when an account reaches its threshold (90% by default).
- A chat with background work (subagents, background commands) waits for it to finish before it moves.
- Account caps: stop using an account at a share of its week or 5-hour window, say 70%, until that window resets.
- Resume after limits (opt-in): chats stopped by a usage limit continue on their own once their account has room again.
- 5-hour and weekly limits for every account, read the way `/usage` does (no message sent), with pace forecasts.
- Optional notifications at 80% and 95%.
- Live limits in Terminal chats (opt-in): limits recorded after every reply through Claude's statusline; your own statusline keeps running.
- Token totals per day, model and folder from local session logs, with optional cost estimates from your own price list.
- Keep Mac awake (opt-in): no sleep between the times you choose, so chats keep running overnight.

**Chats**

- Move an open chat to another account with its history, after its current reply, in the same panel or terminal.
- Sessions lists every running chat, the account it is on, and the ones still on an old account after you reassigned their folder.
- Chats moved or resumed by Spillover never run as a hidden second copy.

**MCP servers**

- An MCP servers page: set up a server once for the computer, and every chat on every account gets it.
- Servers that sign in through a browser sign in once, through mcp-remote (installed at a pinned version, without install scripts); Spillover only checks that a sign-in exists, never reads it.
- Servers that take a token keep it in Spillover's owner-only files; it goes straight to the server and is never shown again.
- One server can be added several times (two accounts on the same service, say), and every entry can be renamed.
- Finds servers in every account's settings, user-wide and per folder, lists each one once with every place it is set up, and moves it in under the name you choose, removing it from those places.
- Token entries move to another computer of yours with `spillover mcp export | ssh <computer> spillover mcp import`; the export refuses to print to a screen.

**Herdr**

- Reaches Claude chats running in Herdr terminals, on macOS and Linux (Setup → Herdr, shown when Herdr is installed).
- Terminal chats in Herdr are moved between accounts and resumed after a limit, like chats in the editor panel.
- A moved chat whose terminal ended comes back in its own tab, with its name, space and tab.
- When a chat is waiting on a question in Claude (a permission, a sign-in), Spillover does not type into it and tells you instead.

**Linux**

- A `.deb` package with the `spillover` command, its launcher and Spillover Desktop: a tray app with the same pages as the macOS app.
- Terminals first: folders get their accounts through a `claude` command first on your `PATH`; editors are optional.
- Limit checks, Auto moves, resume after limits and account logins work from the desktop app, with desktop notifications.

**Command line and safety**

- A CLI with the same features, `--json` output for scripts and front ends, and `spillover doctor` health checks.
- Never reads, copies or stores a Claude login token; files are owner-only.
- Every change to your editor or shell is backed up and can be undone in one step.
- No network requests of its own (limits are read through the official Claude CLI). Free and open source (MIT), no account, no telemetry.

**Planned**

- Delegates: hand bounded work to models on other providers (for example Alibaba Cloud Model Studio) from Spillover, with an optional block for Claude's global instructions so Claude Code uses them for subagents.
- Start new chats on another provider when every Claude account is full.
- Codex and other tools.

## Screenshots

<p align="center">
  <img src="docs/screenshots/popover-light.png" width="280" alt="Menu bar popover in light mode: one tile per account with session and week rings, and a pace chart">
  &nbsp;
  <img src="docs/screenshots/popover-dark.png" width="280" alt="Menu bar popover in dark mode">
</p>

![Overview: every account's session and week limits, a pace forecast and the account with the most room](docs/screenshots/overview-light.png)

![Overview in dark mode](docs/screenshots/overview-dark.png)

| Accounts | Folders |
| --- | --- |
| ![Accounts: each Claude login with its limits and assigned folders](docs/screenshots/accounts-light.png) | ![Folders: each project folder and the account it uses](docs/screenshots/folders-light.png) |
| **Sessions** | **Usage** |
| ![Sessions: every running chat and its account, with a move button for one on an old account](docs/screenshots/sessions-dark.png) | ![Usage: tokens per day, by model and by folder, and the limit history](docs/screenshots/usage-light.png) |

All screenshots use made-up sample data (`scripts/seed-demo.swift`).

## How it works

Claude Code reads its configuration — including which login to use — from `CLAUDE_CONFIG_DIR`. Each Spillover **account** is simply its own config directory with its own login (Claude Code stores each directory's login in a separate macOS Keychain item).

The Claude Code VS Code extension has a user setting, `claudeCode.claudeProcessWrapper`, that names a program to run instead of Claude. Spillover points it at its small launcher. Every time a Claude session starts, the launcher looks at the session's folder, picks the account assigned to it, sets `CLAUDE_CONFIG_DIR`, and hands over to the real Claude binary. Terminals get the same behaviour through a `claude` command placed first on your `PATH`.

```text
VS Code Claude panel ─┐
VS Code terminal ─────┼─► spillover-launch ──► which account owns this folder? ──► real claude
any other terminal ───┘                          (routes you set in the app)         with that account
```

Rules:

- A folder's account applies to everything inside it. The most specific assignment wins.
- Folders you never assigned behave exactly as before (your normal login).
- If an assignment cannot be honoured (account removed, its folder missing, settings unreadable), Claude **refuses to start** in that folder and says why, rather than silently using a different subscription. Emergency override: `SPILLOVER_BYPASS=1`.
- Changes apply to **new** sessions. A chat that is already open keeps its account until you start a new one.

## Install

Spillover needs macOS 14 (Sonoma) or later and runs on Apple silicon and Intel Macs.

### Download

1. Download **Spillover-x.y.z.dmg** from the [latest release](https://github.com/Saad-ISAA/spillover/releases/latest).
2. Open it and drag **Spillover** onto **Applications**.
3. Open Spillover from Applications. It lives in the menu bar.

Each release lists SHA-256 checksums in `SHA256SUMS` (`shasum -a 256 Spillover-x.y.z.dmg` to compare).

If macOS says the app cannot be opened because it is from an unidentified developer, go to
**System Settings → Privacy & Security** and choose **Open Anyway** next to Spillover (needed once).

### Homebrew

```sh
brew install --cask saad-isaa/spillover/spillover
```

This also puts the `spillover` command on your `PATH`. Update with `brew upgrade --cask spillover`.

### Linux

Build the `.deb` from source (needs Swift, Rust and Node.js), then install it:

```sh
git clone https://github.com/Saad-ISAA/spillover.git
cd spillover
scripts/build-deb.sh
sudo apt install ./dist/spillover_*_amd64.deb
```

Then run `spillover install --shell` so `claude` in your terminals follows your folder assignments, and open Spillover Desktop from your applications.

### Build from source

Needs Xcode or the Xcode Command Line Tools; no Apple developer account.

```sh
git clone https://github.com/Saad-ISAA/spillover.git
cd spillover
scripts/build-app.sh
cp -R dist/Spillover.app /Applications/
open /Applications/Spillover.app
```

### Uninstall

In Spillover, choose **Setup → Undo all changes** first, so your editor and shell settings go back
to how they were. Then quit Spillover from its menu and move it to the Bin (or
`brew uninstall --cask spillover`). Your accounts stay in `~/.spillover`; delete that folder if you
no longer need them (their logins stay in Keychain until you log out of each first).

## First steps (in the app)

1. **Accounts → Add account.** Name it (e.g. *Work*), choose which of your existing settings, skills, commands and MCP servers to reuse, and log in: a Terminal window opens the official `claude auth login`. Log in with the subscription you want for that account. Repeat for each subscription.
2. **Folders → Assign a folder…** Pick the account, then the project folder. Recent VS Code folders are listed with a one-click account picker.
3. **Setup → Visual Studio Code → Connect.** Then start a new Claude chat (or reload the window).
4. Optional: **Setup → Terminals** so `claude` in any terminal follows the same assignments, and **Usage → Live limits in Terminal chats** if you want limits updated after every Terminal reply.

Already using `CLAUDE_CONFIG_DIR` folders by hand? **Accounts → Add account → Existing config folder** adopts them and keeps their logins.

## What Spillover changes on your Mac

| Where | What | Undo |
| --- | --- | --- |
| `~/.spillover/` | Its own state: accounts, folder assignments, launcher, logs, backups | delete the folder |
| VS Code user `settings.json` | one key: `claudeCode.claudeProcessWrapper` (backup kept) | Setup → Disconnect |
| `~/.zshrc` | a marked block that puts `~/.spillover/shims` first on `PATH` (only if you turn on Terminals) | Setup → Terminals off |
| An account's Claude `settings.json` | `statusLine` set to Spillover's usage recorder; your own statusline keeps running (only if you turn on Live limits in Terminal chats) | Usage → Live limits in Terminal chats off |

**Setup → Undo all changes** reverts every row above in one step. Accounts, logins and folder assignments are kept.

## Usage limits

Spillover checks every account's 5-hour and weekly limits every few minutes, the same way Claude Code's `/usage` does and without sending a message: it runs `claude -p /usage` for the account (a local command that uses no tokens) and reads the usage that Claude caches in the account's `.claude.json`. Spillover never reads your login. Optionally, *Usage → Live limits in Terminal chats* also records limits after every reply in Terminal chats, through Claude's statusline.

Token totals come from each account's local session logs (`projects/**/*.jsonl`). Spillover reads only the usage counters, model and folder of each reply. It ships no prices; to see estimated cost, add your own `~/.spillover/prices.json`:

```json
{ "models": { "claude-opus": { "input": 15, "output": 75, "cacheWrite": 18.75, "cacheRead": 1.5 } } }
```

(USD per million tokens; keys match model ids by prefix. Unknown models are reported as unpriced, never as zero.)

## Command line

The app bundles a CLI with the same features, handy for scripts and troubleshooting:

```sh
spillover status                     # accounts, logins, limits, assignments, setup
spillover route which ~/Code/app     # which account would Claude use here?
spillover sessions                   # running Claude sessions and their accounts
spillover stopped                    # chats stopped by a usage limit, and when each resumes
spillover sync-history               # bring VS Code's copy of chat histories up to date
spillover doctor                     # read-only health checks
spillover log 20                     # recent launch decisions
spillover help                       # everything else
```

After connecting anything in the app, the CLI is at `~/.spillover/bin/spillover`.

## Limitations

- macOS and Linux. Remote development (SSH, containers, WSL) runs Claude on the remote machine, outside Spillover's reach.
- Relies on the Claude Code extension's `claudeCode.claudeProcessWrapper` setting. **Health** warns if an extension update changes it.
- The Claude panel's *Account & Usage* view may show “Auth method: Not specified” for routed sessions; the account, plan and usage shown are correct.
- Resuming chats types into VS Code through the Accessibility permission. Builds are not signed with a Developer ID yet, so after an update macOS may keep showing Spillover as allowed while ignoring it: remove it from **Privacy & Security → Accessibility** with **–** and allow it again.
- Logins themselves are handled entirely by Claude Code. Spillover does not log you in or out by itself; it opens the official commands.

## Security

See [SECURITY.md](SECURITY.md) and [docs/threat-model.md](docs/threat-model.md). In short: no token access, owner-only files, fail-closed routing, no network access of its own (limits are read through the official Claude CLI), and every change reversible.

## License

MIT — see [LICENSE](LICENSE).

Spillover is an independent project. It is not affiliated with or endorsed by Anthropic. Claude and
Claude Code are trademarks of Anthropic.
