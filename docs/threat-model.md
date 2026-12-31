# Threat model

## What Spillover protects

1. **Subscription credentials.** Claude Code's OAuth logins live in the macOS Keychain, one item per
   config directory. Losing one means account takeover.
2. **Correct attribution.** Work done in a folder must be billed to the subscription the user
   assigned. Silently using another account is a correctness and, for team plans, a compliance
   failure.
3. **The user's tool configuration.** VS Code settings, shell startup files and Claude settings
   belong to the user and must survive Spillover being installed, updated and removed.

## Trust boundaries

```text
User ──► Spillover app / CLI ──► ~/.spillover (owner-only files)
                                   │
VS Code extension ──► spillover-launch ──► reads routes/profiles ──► execs real Claude
Terminal shell ─────► shims/claude ──────┘
Claude Code ──► spillover statusline (stdin JSON) ──► usage/<profile>.json
Spillover app ──► claude -p /usage (per account) ──► <account>/.claude.json usage cache ──► usage/<profile>.json
```

- Spillover runs entirely as the user. It has no daemon, no privileged helper and no network
  access of its own. To read limits it runs the official Claude CLI's local `/usage` command,
  which contacts Anthropic with the account's own login; Spillover reads only the usage
  percentages the CLI caches.
- The launcher runs on **every** Claude start, so whatever it reads (routes, profiles, its own
  binary) is security-relevant.

## What goes to whom

| A folder set to | Its chats, with the code and files they read, go to |
| --- | --- |
| nothing, *Claude as usual* or a Claude model | Anthropic, on the folder's account |
| a delegate tier | the provider of the tier's day or night model, through the gateway on `127.0.0.1` |
| a delegate tier while delegating is paused or the gateway is down | Anthropic, on the folder's account |

A conversation keeps its history when its folder's setting changes. Resumed on the other side, all
of it goes to the new receiver, so a chat that began on Claude is sent in full to the tier's
provider once its folder is set to a tier.

## Threats and controls

| Threat | Control | Where |
| --- | --- | --- |
| Spillover leaks a token (log, crash, UI) | Never reads Keychain item data; only checks item names. Launch log records no arguments. One redaction function for log text. | `KeychainSlot.swift`, `LaunchLog.swift`, `Redaction.swift` |
| Another local user edits routes to swap accounts | Routes and the Spillover folder must be owned by the user and not group/world-writable; otherwise every launch is refused. | `RouteStore.load` |
| Another local user replaces the launcher | Launcher lives in a `0700` folder; Health reports ownership/permission problems. | `SafeFS`, `Doctor` |
| A broken assignment silently bills another subscription | Fail closed: a routed folder whose profile or directory is missing refuses to start. Unrouted folders are untouched by design. | `Resolver`, `LaunchPlanner` |
| Launch loop (shim executes itself) | Locator excludes the launcher and the shims folder by real path. | `RealClaudeLocator` |
| Crafted folder names (newlines, quotes, `$()`) | No shell parsing of paths; generated scripts quote every value; log lines escape newlines. | `PathNormalizer`, `ShellQuote`, `LaunchLog` |
| Editor settings corrupted by an edit | Byte-preserving JSONC edit of one key; verify before write; timestamped backup; exact restore. | `JSONCDocument`, `VSCodeInstaller` |
| Another tool's wrapper clobbered | Refuse to replace without explicit confirmation; restore it on disconnect. | `VSCodeInstaller` |
| Credentials shared between accounts by mistake | Sharing uses an allow-list; identity, credential and history files are on a never-share list. | `ProfileSharing` |
| An extension update changes the wrapper contract | Health checks the installed extension's setting and its scope. | `ExtensionContract` |
| The Orca plugin leaks or is used to act | It runs only read commands, through `mcp-server call`, so ids and emails are masked before they leave Spillover. The Spillover path is quoted or refused. It reads only terminals it opened. Over SSH the destination is allow-listed, ssh never prompts or forwards anything, and host key checking stays as the user set it. | [spillover-orca](https://github.com/Saad-ISAA/spillover-orca) |
| A folder's chats go to another provider without anyone meaning to | Only a tier set on a folder does that, and only a person sets one: the CLI and both apps name the providers and ask first, no default, migration or MCP tool sets a tier. `status`, `where_am_i` and the Folders page show the setting and the folder it comes from. A `folder-models.json` that is broken, or that others can write, counts as no setting: Claude as usual. A `claude` started from a tier chat's shell in another folder does not inherit the gateway. | `FolderModels`, `LaunchPlanner` |
| Leaving out tool servers shows a key, drops a setting or stops a chat from starting | Lists of servers read names only; commands, addresses, headers and environment are never decoded, printed or stored. The names are merged into the settings the chat was given. Settings given as text are passed on as text and Spillover stores nothing. Settings given as a file need a merged copy, since Claude takes only one `--settings`. **Guaranteed:** the copy is owner-only, in `cache/chat-settings`; its text is not in the launch log, Health or the process list; none is made of a file with `env`, headers, a name that speaks of a key, or a text that speaks of one or looks like one (commands in rules and hooks too), nor of one whose rules depend on where it is or that has a name twice. The chat then starts with every server and Health says why. A copy stays while its chat runs; it is removed when the last choice goes, otherwise ten minutes or more after the chat ended, at the next such start, change or look by the app. **Not guaranteed:** that every key is recognised. One that looks like an ordinary word, in a text that does not say so, is copied and stays readable for your own user until the copy is removed. With only the command line, a copy whose chat ends after the last choice went stays until the next `spillover state` or change of a choice. | `FolderServers`, `ToolServers`, `LeftOutServers` |
| Text the ops bot reads talks it into misusing the act tools, or into more than they allow | Its chats have Spillover's own tools only, so nothing from the web, a file or another server reaches them through a tool, and there is no shell to go around the tools. The launcher sets this for every chat in the bot's folder, as an allow-list in two layers: what the chat is given, and a hook that refuses any other call. The act server reads the arguments of the Claude process that started it and refuses when the limit is missing there or in another chat in the bot's folder. No act tool changes the limit; a chat it moves starts through the launcher again. Left: messages sent to the bot, the files Claude reads as instructions, and hooks, which run outside the model. Someone with a shell as the user can run `spillover` directly and needs no ops bot. | `OpsLimit`, `LaunchPlanner`, `ActGuard` |
| Supply chain | No third-party dependencies. | `Package.swift` |

## Out of scope

- A local attacker running as the same user (they can read the Keychain through Claude Code itself).
- Remote development hosts (SSH, containers): Claude runs there, outside Spillover.
- Provider terms of service: Spillover manages accounts you own; it does not rotate accounts to
  get around limits.
