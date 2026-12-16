# Development

```sh
swift build                 # debug build of everything
swift test                  # unit, integration and architecture tests (temp directories only)
node --test 'integrations/orca-plugin/test/*.test.ts'   # the Orca plugin (Node 22.18+)
scripts/build-app.sh        # release Spillover.app in dist/
```

Requirements: macOS 14+, Xcode or the Command Line Tools (Swift 6 toolchain; the package uses the
Swift 5 language mode).

## Layout

```text
Sources/SpilloverCore/
  Config/         SBEnvironment, SBPaths — the only reader of the environment
  Security/       SafeFS (owner-only atomic writes), Redaction
  Profiles/       Profile registry, Keychain slot names, Claude CLI, sharing, command runner
  Routing/        PathNormalizer, RouteTable, RouteStore, Resolver, FolderModels (a folder's model)
  Launch/         LaunchPlanner, RealClaudeLocator, LaunchLog, shell shim, Terminal launcher
  Integrations/   JSONC editor, VS Code installer, extension contract, recent workspaces
  Usage/          statusline capture/installer, local token scanner, headroom advisor
  Doctor/         read-only health checks
  Service/        AppService (shared by CLI and app), Setup
Sources/spillover/          CLI
Sources/spillover-launch/   launcher
Sources/SpilloverApp/       menu bar app (macOS)
apps/desktop/               desktop app for Linux (and later Windows): Tauri shell + Svelte UI
Tests/SpilloverCoreTests/   tests, including ArchitectureTests
```

See [architecture.md](architecture.md) for the single-owner rules the tests enforce.

## Trying it without touching your setup

Everything is derived from `$HOME` (and `SPILLOVER_HOME`), so a throwaway home is a complete
sandbox:

```sh
DEMO=$(mktemp -d)
mkdir -p "$DEMO/bin" "$DEMO/Code/app"
printf '#!/bin/sh\necho "claude with CLAUDE_CONFIG_DIR=${CLAUDE_CONFIG_DIR:-<unset>}"\n' > "$DEMO/bin/claude"
chmod +x "$DEMO/bin/claude"
export HOME="$DEMO" SPILLOVER_REAL_CLAUDE="$DEMO/bin/claude"

.build/debug/spillover profile create Work
.build/debug/spillover route set "$DEMO/Code/app" work
cd "$DEMO/Code/app" && "$OLDPWD/.build/debug/spillover-launch"
```

`SPILLOVER_REAL_CLAUDE` points the launcher at a stand-in for Claude.

To look at every screen with realistic sample data (three accounts, limits with a week of
history, a month of token counts), seed a fresh home and capture it in light or dark:

```sh
DEMO=$(mktemp -d)
swift scripts/seed-demo.swift "$DEMO"
scripts/demo-screenshot.sh "$DEMO" popover /tmp/popover.png dark   # or main:overview, main:usage, ...
```

The seed also writes made-up running chats (`demo-sessions.json`); with
`SPILLOVER_DEMO_SESSIONS` set the app shows those instead of the real process table, so
screenshots never include this machine's own folders, and moves and limit checks are off.

When window capture is unavailable (a locked screen, a headless session), render the popover, the
Overview's Auto resume panel, the menu bar glyph states and the mark to PNG files instead; native menus and pickers show as
placeholders in this mode:

```sh
HOME="$DEMO" SPILLOVER_DEMO_SESSIONS="$DEMO/demo-sessions.json" SPILLOVER_DEMO_RENDER=/tmp/spillover-render .build/debug/SpilloverApp
```

## Linux

The CLI and launcher build with the Swift toolchain for Linux (`swift build`). The desktop app in
`apps/desktop` is a Tauri v2 shell (Rust, `src-tauri/`) around a Svelte front end (`src/`). It
contains no rules of its own: it runs the `spillover` command and renders its JSON, described in
[state-json.md](state-json.md). When something is missing from that JSON, add it to the Swift
core and the CLI, not to the front end.

Requirements, besides Swift: Node.js 20 or later with npm, Rust (stable) with cargo, and the
system packages Tauri needs on Linux (on Debian and Ubuntu: `libwebkit2gtk-4.1-dev`,
`libayatana-appindicator3-dev`, `librsvg2-dev`, `build-essential`).

```sh
swift build                                   # the CLI the app runs
cd apps/desktop
npm ci
npm run check                                 # type checks
npm test                                      # unit tests of the formatting and chart helpers
npm run build && (cd src-tauri && cargo build --features custom-protocol)
SPILLOVER_CLI="$PWD/../../.build/debug/spillover" src-tauri/target/debug/spillover-desktop
```

`npm run tauri dev` runs the app against the Vite dev server with live reload instead.

Platform specifics (opening a terminal, revealing a folder, editor icons) live in
`src-tauri/src/platform/`, one file per system. Everything else is shared, so a Windows build
needs only its own module there and the CLI built for Windows.

Settings for the app's process:

| Variable | Effect |
| --- | --- |
| `SPILLOVER_CLI` | The `spillover` binary to run. Default: next to the app, then `PATH`. |
| `SPILLOVER_APPEARANCE` | `light`, `dark` or `system`, overriding the saved choice. |
| `SPILLOVER_SECTION` | The main window section to open on (`overview`, `accounts`, ...). |
| `SPILLOVER_VIEW=popover` | Open the tray panel as a normal window (for screenshots). |
| `--hidden`, `--panel` | Start in the tray only, or with the tray panel open. |

To look at the app with made-up data and no display, seed a demo home and run it on a virtual
screen:

```sh
DEMO=$(mktemp -d)
swift scripts/seed-demo.swift "$DEMO"
Xvfb :99 -screen 0 1440x900x24 &
DISPLAY=:99 HOME="$DEMO" SPILLOVER_REAL_CLAUDE="$DEMO/bin/claude" \
  SPILLOVER_DEMO_SESSIONS="$DEMO/demo-sessions.json" SPILLOVER_CLI="$PWD/.build/debug/spillover" \
  SPILLOVER_SECTION=usage SPILLOVER_APPEARANCE=dark \
  apps/desktop/src-tauri/target/debug/spillover-desktop &
sleep 6; DISPLAY=:99 import -window root /tmp/usage-dark.png
```

## Conventions

- New behaviour goes into the core's existing owner for that concern (see the table in
  architecture.md). If none fits, add a new owner and a test that keeps it the only one.
- Tests never reach the machine's own gateway. In a test run the real command runner refuses
  `systemctl`, `launchctl`, `lsof`, the `kill` commands and the gateway's port, and Spillover signals
  only processes the test started (`TestRunGuard`). Use `FakeRunner`: it is also the process table,
  the port and the signals. A script or test that starts a built `spillover` sets
  `SPILLOVER_TEST_RUN=1` for it.
- No third-party dependencies without discussion.
- Never read secret Keychain data, never log arguments, never write outside `~/.spillover`
  except through the installers (which back up and can undo).
