#!/bin/bash
# End-to-end smoke test of the CLI and launcher on Linux, in a throwaway HOME.
#
#   swift build && scripts/linux-smoke.sh
#
# Everything happens under a new temp directory: its own HOME, PATH and a stub `claude` that
# prints what it was started with. Nothing in the real home folder, shell files or PATH is
# touched, and no real Claude binary runs. The temp directory is removed at the end unless
# KEEP=1 is set.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${BIN:-$REPO/.build/debug}"
SB=$(mktemp -d "${TMPDIR:-/tmp}/spillover-smoke.XXXXXX")
[ "${KEEP:-0}" = 1 ] || trap 'rm -rf "$SB"' EXIT
FAILS=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILS=$((FAILS + 1)); }
check() { # check <name> <haystack> <needle>
    case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (wanted: $3)"; printf '%s\n' "$2" | sed 's/^/      /' ;; esac
}

mkdir -p "$SB/home" "$SB/stub" "$SB/proj/client-a/sub" "$SB/proj/other" "$SB/procbin"
# The stub logs each call with the account it ran under, then prints what it was given.
cat > "$SB/stub/claude" <<STUB
#!/bin/sh
echo "\${CLAUDE_CONFIG_DIR-default} \$*" >> "$SB/claude-calls.log"
echo "STUB args=\$*"
echo "STUB CLAUDE_CONFIG_DIR=\${CLAUDE_CONFIG_DIR-<unset>}"
echo "STUB SPILLOVER_PROFILE=\${SPILLOVER_PROFILE-<unset>}"
STUB
chmod +x "$SB/stub/claude"
# A fake systemctl, first on PATH, so the real user systemd is never asked to do anything.
printf '#!/bin/sh\necho "$*" >> "%s"\n' "$SB/systemctl-calls.log" > "$SB/stub/systemctl"
chmod +x "$SB/stub/systemctl"

# A clean environment: only these variables reach the tools.
E() { env -i HOME="$SB/home" PATH="$SB/home/.spillover/shims:$SB/stub:/usr/bin:/bin" \
    TMPDIR="$SB" SPILLOVER_TEST_RUN=1 LANG=C.UTF-8 "$@"; }
S() { E timeout 20 "$BIN/spillover" "$@" </dev/null 2>&1; }
L() { local dir="$1"; shift; (cd "$dir" && E timeout 10 claude "$@" 2>&1); echo "exit=$?"; }

out=$(S install --shell)
check "install --shell" "$out" "shell: updated"
[ -x "$SB/home/.spillover/shims/claude" ] && pass "shim installed" || fail "shim installed"
check "bash startup file puts the shims on PATH" "$(cat "$SB/home/.bashrc" 2>/dev/null)" '$HOME/.spillover/shims'

S profile create alpha >/dev/null
S profile create beta >/dev/null
check "profiles created" "$(S profile list)" "beta"
S route set "$SB/proj/client-a" beta >/dev/null
check "route which (below a routed folder)" "$(S route which "$SB/proj/client-a/sub")" "beta [beta]"

mkdir -p "$SB/proj/CLIENT-A"
check "routes are case-sensitive (Linux file systems are)" "$(S route which "$SB/proj/CLIENT-A")" "no route"
# VS Code keeps its settings in ~/.config/Code/User on Linux.
mkdir -p "$SB/home/.config/Code/User"
printf '{\n  "editor.fontSize": 13\n}\n' > "$SB/home/.config/Code/User/settings.json"
check "VS Code found under ~/.config" "$(S doctor)" "Not connected. Run \`spillover install --editor code\`"
check "install --editor code" "$(S install --editor code)" "✓"
settings=$(cat "$SB/home/.config/Code/User/settings.json")
check "VS Code settings name the launcher" "$settings" "\"claudeCode.claudeProcessWrapper\": \"$SB/home/.spillover/bin/spillover-launch\""
check "VS Code settings keep the user's own keys" "$settings" '"editor.fontSize": 13'
printf '#!/bin/sh\necho "code $*" >> "%s"\n' "$SB/editor-calls.log" > "$SB/stub/code"; chmod +x "$SB/stub/code"
check "open: runs the editor's launcher" "$(S open "$SB/proj/other" --editor code; cat "$SB/editor-calls.log" 2>/dev/null)" "code $SB/proj/other"
check "login --terminal: clear Linux message" "$(S profile login beta --terminal)" "macOS-only"
check "doctor sees VS Code connected" "$(S doctor)" "Claude panel sessions are routed by Spillover."

out=$(L "$SB/proj/client-a/sub" --version)
check "shim: routed folder gets the profile dir" "$out" "CLAUDE_CONFIG_DIR=$SB/home/.spillover/profiles/beta"
check "shim: arguments passed through" "$out" "STUB args=--version"

out=$(L "$SB/proj/other" -p hi)
check "shim: unrouted folder leaves the variable unset" "$out" "CLAUDE_CONFIG_DIR=<unset>"

out=$(cd "$SB/proj/client-a" && E timeout 10 "$SB/home/.spillover/bin/spillover-launch" "$SB/stub/claude" --resume x 2>&1)
check "editor wrapper: routed" "$out" "CLAUDE_CONFIG_DIR=$SB/home/.spillover/profiles/beta"
check "editor wrapper: editor's binary name dropped" "$out" "STUB args=--resume x"

S route set "$SB/proj/other" alpha >/dev/null
rm -rf "$SB/home/.spillover/profiles/alpha"
out=$(L "$SB/proj/other" -p hi)
check "fail closed: missing profile folder refuses" "$out" "exit=78"
case "$out" in *STUB*) fail "fail closed: stub must not run" ;; *) pass "fail closed: stub did not run" ;; esac

out=$(S doctor)
check "doctor: Default login missing" "$out" "Login for Default: No saved login"
mkdir -p "$SB/home/.claude"
printf placeholder > "$SB/home/.claude/.credentials.json"
printf placeholder > "$SB/home/.spillover/profiles/beta/.credentials.json"
out=$(S doctor)
case "$out" in *"Login for Default"*|*"Login for beta"*) fail "doctor: logins found from credential files" ;;
    *) pass "doctor: logins found from credential files" ;; esac
check "doctor: alpha still has no login" "$out" "Login for alpha: No saved login"

check "launch log records decisions" "$(S log 10)" "result=refused:profileDirectoryMissing"

# A copy of sleep named claude, started in a routed folder with beta's environment.
cp /bin/sleep "$SB/procbin/claude"
(cd "$SB/proj/client-a" && exec env -i CLAUDE_CONFIG_DIR="$SB/home/.spillover/profiles/beta" \
    SPILLOVER_PROFILE=beta "$SB/procbin/claude" 30) &
PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -r "/proc/$PID/environ" ] && break; sleep 0.2; done
out=$(S sessions)
kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null
line=$(printf '%s\n' "$out" | grep "^$PID ")
check "sessions: /proc scan lists the process" "$line" "$SB/proj/client-a"
check "sessions: account read from its environment" "$line" "beta"

UNITS="$SB/home/.config/systemd/user"
[ "$(E sh -c 'command -v systemctl')" = "$SB/stub/systemctl" ] || { echo "fake systemctl not first on PATH; stopping"; exit 1; }
out=$(S install --usage-timer)
check "install --usage-timer" "$out" "usage timer: wrote"
[ -f "$UNITS/spillover-usage.service" ] && [ -f "$UNITS/spillover-usage.timer" ] && pass "unit files written" || fail "unit files written"
check "service runs the installed CLI" "$(cat "$UNITS/spillover-usage.service" 2>/dev/null)" "ExecStart=\"$SB/home/.spillover/bin/spillover\" usage --refresh"
check "timer enabled" "$(cat "$SB/systemctl-calls.log" 2>/dev/null)" "--user enable --now spillover-usage.timer"

: > "$SB/claude-calls.log"
out=$(S usage --refresh)
check "usage --refresh runs" "$out" "Refreshed usage for"
calls=$(cat "$SB/claude-calls.log")
check "refresh: Default (has a login) checked" "$calls" "default -p /usage"
check "refresh: beta (has a login) checked" "$calls" "profiles/beta -p /usage"
case "$calls" in *profiles/alpha*) fail "refresh: alpha (no login) skipped" ;; *) pass "refresh: alpha (no login) skipped" ;; esac

out=$(S uninstall)
check "uninstall disables the timer" "$(cat "$SB/systemctl-calls.log")" "--user disable --now spillover-usage.timer"
[ -e "$UNITS/spillover-usage.timer" ] && fail "unit files removed" || pass "unit files removed"

check "uninstall" "$out" "binaries: removed"
[ -e "$SB/home/.spillover/shims/claude" ] && fail "shim removed" || pass "shim removed"
case "$(cat "$SB/home/.config/Code/User/settings.json")" in *claudeProcessWrapper*) fail "VS Code settings restored" ;; *) pass "VS Code settings restored" ;; esac
case "$(cat "$SB/home/.bashrc" 2>/dev/null)" in *spillover*) fail "bash startup file cleaned" ;; *) pass "bash startup file cleaned" ;; esac

echo
if [ "$FAILS" -eq 0 ]; then echo "All checks passed."; else echo "$FAILS check(s) failed."; fi
[ "${KEEP:-0}" = 1 ] && echo "Sandbox kept at $SB"
exit "$FAILS"
