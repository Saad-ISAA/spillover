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

## What Spillover does

- **Folder trust (2).** Trust is a per-account record. When a conversation is handed to another
  account (a move, a resume after a limit, or the launcher continuing it on the folder's account),
  `ClaudeAccountState.carryTrust` records on the new account the trust the person already gave
  that folder on the account the chat comes from: only when the old account trusted the folder
  (or a folder above it), only for the chat's exact folder, only in an account Spillover made
  (the Default login's file is left to Claude), only in an existing state file that parses as
  JSON, never through a link, and every other key is kept. A folder the person never trusted is
  never trusted for them. This writes an undocumented key; there is no supported alternative.
- **First run (1).** Not skipped: the security notes are for the person to read once per
  account.
- **The account question (3, 4).** The person decided the move in Spillover, so the launcher
  sets Claude's documented `CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG=1` for that one conversation on
  that one account, for 30 minutes after the decision (`MoveConsents`, `moved-chats.json`, written
  when a move ends the chat, when a Herdr chat is restarted on another account after a limit, and
  when Continue gets a stopped chat ready for its account). Every other resume keeps Claude's
  question.
- **Anything still asked.** A chat in a Herdr terminal that waits on a question is never typed
  into (`hc send` refuses a waiting program, and Spillover never forces it). After the restart,
  Spillover reads the terminal's status word (`hc get --json`, nothing on its screen) and reports
  `needsYou` with what Claude waits on and in which terminal, so the apps say "Open the chat and
  answer Claude's question" and offer Continue (`chats continue`), which types the resume message
  only once Claude no longer waits. A limit resume that finds Claude waiting is tried again later.

## Organization accounts

Claude's question 4 exists because a conversation copied into an organization's account may be
readable by that organization's admins. Spillover keeps that decision with the person:

- An account whose login has a Team or Enterprise plan (from `claude auth status`, recorded per
  login in `plans.json`; before that, Claude's own record in the state file) is an organization
  account (`AccountPlans`).
- A move the person starts into such an account shows "… belongs to an organization; its admins
  may be able to read chats moved there" and goes ahead only once confirmed
  (`chats move --confirmed`; the macOS app asks in a dialog).
- Auto never moves a chat, nor resumes a conversation, into an organization account unless the
  person allowed it for that account (`policy org-moves <id> on`, off by default; Accounts in the
  desktop app). New chats there are not moves and are unaffected. Auto also never moves a chat into
  an account that has not been through Claude's first-run screens, since nobody is there to answer
  them.
