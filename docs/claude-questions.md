# Questions Claude asks when a chat changes account

When Spillover moves a chat to another account (or resumes it there after a limit), Claude Code
starts again on that account with the conversation's history. Before it continues, Claude may
stop and ask the person something. A chat waiting on such a question does nothing until someone
answers it, so Spillover must not type into it (the text could answer the question wrongly) and
must not report the move as finished.

Checked against Claude Code 2.1.340 (its `--help`, its changelog, the state files it writes and
the text in the installed program; nothing was patched or run against Claude's servers).

| # | What Claude shows | When | Where Claude keeps the answer | Supported way to avoid it |
|---|---|---|---|---|
| 1 | First-run screens: theme, then security notes ("You're responsible for Claude's actions… Press Enter to continue") | The first interactive start on an account (config folder) that never finished them | `hasCompletedOnboarding` (and `lastOnboardingVersion`) in the account's `.claude.json` | None. Not skipped by Spillover. |
| 2 | Folder trust ("Quick safety check… No, exit / Yes, I trust this folder"; Enter exits) | An interactive start in a folder that neither it nor a folder above it was trusted in, on that account | `projects["<folder>"].hasTrustDialogAccepted` in the account's `.claude.json` | None documented (`--trust-workspace` exists only for a few subcommands; `claude -p` skips it). |
| 3 | "Logged in as … ❯ Exit Claude Code / Change login / Copy to … and continue" | Resuming a conversation that was started on another login or organization (added in 2.1.339) | A "don't ask again" choice per login | Yes: `CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG=1` (changelog 2.1.339). |
| 4 | "Continuing this conversation in a new account shares its history… Its organization's admins may be able to read it. Continue / Go Back" | After choosing "Copy to … and continue" in 3 | Part of 3 | Same as 3. |

The account state file is `<config folder>/.claude.json` for an account Spillover made, and
`~/.claude.json` for the Default login. Its keys are Claude's own and undocumented; Spillover
only relies on them where nothing else exists, and fails safe when they change (an answer it
cannot read counts as "not answered").
