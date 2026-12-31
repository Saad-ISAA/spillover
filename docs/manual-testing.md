# Manual test checklist

Automated tests cover the core with temporary directories. These steps check the parts that need a
real Mac, real Claude subscriptions and a real VS Code. You need two Claude subscriptions (two
different logins) to test routing end to end.

Build and open the app:

```sh
scripts/build-app.sh
open dist/Spillover.app
```

## 1. First launch

- [ ] The main window opens by itself on *Overview*; *Accounts* has the *Getting started* checklist.
- [ ] A Spillover icon is in the menu bar; there is no Dock icon.
- [ ] *Accounts* shows *Default* with your current login (masked email, plan).

## 2. Accounts

- [ ] *Add account* → name "Work", keep the default shared items, *Open the login now* on → *Add*.
- [ ] A Terminal window runs `claude auth login`; log in with subscription A in the browser.
- [ ] Within a few seconds the app shows "Work" as logged in with A's (masked) email and plan.
- [ ] Repeat for "Personal" with subscription B.
- [ ] In Terminal: `CLAUDE_CONFIG_DIR=~/.spillover/profiles/work claude auth status` shows A;
      the same for `personal` shows B; plain `claude auth status` still shows your Default login.

Already have hand-made `CLAUDE_CONFIG_DIR` folders? Test *Add account → Existing config folder*
instead; the existing login must be kept.

## 3. Folders & bots

- [ ] *Folders & bots → Assign a folder… → Work…* → choose project folder X.
- [ ] Assign project folder Y to Personal.
- [ ] *Which account will Claude use here?* → X/subfolder shows Work "via X"; an unassigned folder
      shows *No assignment*.

## 4. VS Code panel

- [ ] *Setup → Visual Studio Code → Connect*. If another wrapper was set, the app asks before
      replacing it.
- [ ] Open X and Y in two VS Code windows (`code -n X`, `code -n Y`).
- [ ] In each window start a new Claude chat, send "hi", open *Account & Usage*: X shows
      subscription A, Y shows B.
- [ ] *Sessions* lists both chats with the right account and "As assigned".
- [ ] *Health → Recent launches* shows `routed` entries for both folders.
- [ ] An unassigned folder's window still uses the Default login.

## 5. Reassignment

- [ ] Reassign Y to Work. *Sessions* marks Y's running chat "Restart for Work" and the popover
      shows the stale-session hint.
- [ ] Start a new chat in Y: it is on A now; the hint disappears.

## 6. Refusal (fail closed)

- [ ] Rename `~/.spillover/profiles/personal` temporarily, assign a folder to Personal, start a
      chat there: Claude refuses with a message naming the missing folder. Other folders still work.
- [ ] `SPILLOVER_BYPASS=1 claude` in that folder starts Claude without routing.
- [ ] Rename the folder back.

## 7. Terminals

- [ ] *Setup → Terminals* on; open a new terminal.
- [ ] `cd X && claude auth status` → A; `cd Y && claude auth status` → assigned account;
      elsewhere → Default.
- [ ] VS Code's integrated terminal behaves the same.

## 8. Usage

- [ ] Within a minute of opening the app, every logged-in account shows 5h / 7d limits without
      sending a message (they match `/usage` in that account).
- [ ] *Usage → Live limits in Terminal chats* on: your own statusline, if any, still shows.
- [ ] *Usage → Scan* shows token totals and top folders.
- [ ] *Setup → Preferences*: open at login, notifications, menu bar percentage.

## 9. Undo

- [ ] *Setup → Undo all changes*.
- [ ] VS Code `settings.json` and `~/.zshrc` are back to their previous contents (compare with the
      backup in `~/.spillover/backups`), and each account's `settings.json` has its old
      `statusLine`.
- [ ] New Claude chats use the Default login everywhere again. Accounts and folder assignments are
      still listed in the app.

## 10. Health

- [ ] *Health → Run checks* shows no failures on a working setup.
- [ ] `chmod 666 ~/.spillover/routes.json` → Health reports it and new chats in any folder are
      refused. `chmod 600 ~/.spillover/routes.json` restores normal behaviour.

## 11. A folder's model

- [ ] *Folders & bots* → a folder's *Model* → Claude Haiku. A new chat there, and in a folder inside it,
      runs on Haiku; one elsewhere does not.
- [ ] With models set up in Delegates, choosing a tier first names the providers and asks. Cancel
      changes nothing.
- [ ] A tier folder's new chat runs on the tier's model. After `spillover delegate pause` the next
      one runs on the tier's Claude model, and the page says why.
- [ ] *Follow the folders above* returns the folder to what the folder above it has.

## 11a. A folder's tool servers

- [ ] *Folders & bots* → a folder's account menu → *Leave out tool servers…*: your servers by name,
      nothing ticked. Tick one that runs on this computer and save. A new chat there does not list it
      in `/mcp`, and its process is not running; a chat in another folder still has it.
- [ ] A chat that was open keeps its servers until it restarts. A resumed one follows the choice.
- [ ] Spillover's MCP servers are not in the list, and a line says they are chosen under MCP. One your
      own setup has too is named there and at the end of the folder's *MCP* menu.
- [ ] A server that hooks use, or whose plugin has hooks, warns before it is left out. Cancel changes
      nothing.
- [ ] *Follow the folders above* returns the folder to what the folder above it has.

## 12. The Orca panel follows the focused workspace

You need a Mac with the Orca desktop app and Spillover, and a second computer, `user@host`, that runs
Spillover and a Remote Orca Server this Orca is paired with. The examples use a workspace `garden` on
the Mac and a workspace `orchard` on `user@host`. The two computers need different numbers, such as
different account names.

Set up:

1. Run `ssh user@host true` on the Mac. It must end without asking for anything.
2. Run `orca plugin install saad-isaa.spillover`, or `orca plugin update saad-isaa.spillover`
   if it is installed. Compare the list with the plugin's README: it has `workspace.changed` under
   events and no other new access. Run the command Orca prints with `--approve`.
3. In Settings → Plugins → Spillover set *Workspace* to `garden` and *Reach Spillover over SSH* to
   `user@host`.

Local workspace:

4. Focus `garden` and open the Spillover panel.
   - [ ] It says *Numbers from this computer. The focused workspace is on it.*
   - [ ] The status bar item starts with *This computer:* and has the same account.
   - [ ] **Spillover: Refresh now** in the command palette names this computer too.

Remote workspace:

5. Focus `orchard`.
   - [ ] The Mac's numbers disappear at once. No moment shows them under `user@host`.
   - [ ] The panel then says *Numbers from user@host, your pick.* and why, and the account is the one
         on `user@host`. The status bar item starts with *user@host:*, and the command agrees.

Nothing focused:

6. Close every workspace tab, so that Orca shows its start screen.
   - [ ] The panel or the status bar item's tooltip says *user@host, your pick. Orca reports no
         focused workspace.*

Fast switching:

7. Press Refresh, then switch `garden` → `orchard` → `garden` → `orchard` within two seconds, and wait
   20 seconds. Do it again ending on `garden`.
   - [ ] At every moment the account matches the computer that is named. The end matches the focus.
   - [ ] No "Spillover check" terminal stays open in `garden`.

Remote unreachable:

8. Focus `garden`, turn off the network path to `user@host` (its VPN, or stop SSH there), set
   *Minutes between checks* to 1 and focus `orchard`.
   - [ ] Within about 15 seconds: *No numbers from user@host, your pick.* and *Couldn't reach
         user@host* (or *No machine found for*). The status bar says *user@host: no data*. The Mac's
         numbers do not appear.
   - [ ] `garden` still shows the Mac. With the path back, `orchard` works again after Refresh.

No remote picked:

9. Focus `orchard` and clear *Reach Spillover over SSH*.
   - [ ] The numbers go at once. Then the Mac's numbers, named *this computer*, with *No other
         computer is picked in the plugin's settings.*
   - [ ] Set it to `user@host` again: the panel goes back to `user@host`.

The focused id against `workspace.list`, in case a remote workspace has the id of a local one:

10. Make a throwaway plugin that counts the rows with the focused id, and load it:

    ```sh
    mkdir /tmp/focus-probe && cd /tmp/focus-probe
    cat > orca-plugin.json <<'EOF'
    {
      "manifestVersion": 2,
      "execution": "trusted-worker",
      "id": "focus-probe",
      "name": "Focus probe",
      "version": "0.0.1",
      "description": "Prints how many listed workspaces have the focused one's id.",
      "engines": { "orca": ">=1.4.259" },
      "pluginApi": 1,
      "main": "main.mjs",
      "capabilities": [{ "kind": "workspace:read" }],
      "contributes": { "commands": [{ "id": "compare", "title": "Focus probe: Compare" }] }
    }
    EOF
    cat > main.mjs <<'EOF'
    export default (orca) =>
      orca.commands.register('compare', async () => {
        const focus = await orca.host.call('workspace.readContext')
        const { workspaces, truncated } = await orca.host.call('workspace.list')
        const rows = workspaces.filter((w) => w.id === focus?.workspaceId)
        const line = `focused: ${focus?.displayName ?? 'none'}; rows with its id: ${rows.length} (${rows.map((w) => `${w.name} on ${w.hostId}`).join(', ')}); cut short: ${truncated}`
        orca.log(line)
        return line
      })
    EOF
    orca plugin dev load /tmp/focus-probe   # then the command it prints with --approve
    ```

11. Focus `garden`, then `orchard`, then a second workspace on `user@host` made from the same
    repository as one on the Mac. Run **Focus probe: Compare** from the command palette each time, or
    read the lines with `orca plugin logs local.focus-probe`.
    - [ ] `garden`: *rows with its id: 1 (garden on local)*.
    - [ ] Each remote one: *rows with its id: 0*, or a row whose host is not `local`.
    - [ ] A remote one with *1 (… on local)* is the known gap: the panel would show the Mac for it.
          Note both workspaces and report it.
    - [ ] Every line ends with *cut short: false*. With *true* the panel always shows the pick.
12. Remove it: `orca plugin dev unload /tmp/focus-probe && rm -r /tmp/focus-probe`.

## 13. Orca bots and Herdr spaces

On the Mac, with Orca and at least two bots. Herdr is optional: without it, do step 2 for it.
To see the commands that run, keep this open in a Terminal:
`while :; do ps -axo command | grep -E "bin/orca(-ide)? (bot|status)|hc (ls|server)" | grep -v grep; sleep 0.1; done`

1. Open *Folders & bots* in the sidebar.
    - [ ] The page title is *Folders & bots*, with the tabs *Folders*, *Orca bots*, *Herdr spaces*,
          underlined like the ones in Delegates. *Folders* is chosen and looks as it did before.
    - [ ] The Terminal shows no command.
2. With Herdr not installed (or stopped), open *Herdr spaces*.
    - [ ] One quiet line, *Set up Herdr first*, with a button, no switch and no red. Hovering the
          line says why. The button opens Setup.
    - [ ] *Connections* is there, also with neither tool installed. A tool that is not installed has
          a grey dot and says *Herdr: not found*; *Change…* still lets you say where it is. A tool
          that is installed but stopped has a red dot and the reason.
3. Open *Orca bots*.
    - [ ] One line saying what it shows, and a switch that is off. The Terminal shows `status`,
          never `bot list`.
4. Turn the switch on.
    - [ ] One short row per bot: icon, name, model, account, in line with each other. No
          descriptions, ids or paths. Hovering a name shows its folder. `bot list` ran once.
    - [ ] With more than 8 bots: 8 rows and *Show all (n)*, which shows the rest.
    - [ ] Bots on another computer are under *On* and its name, with no menus.
5. Change one bot's model to Haiku and its account to another one, then set both back.
    - [ ] The row follows each change at once. The Terminal shows no command.
    - [ ] While it is set, the folder is in the *Folders* tab under *Assigned*.
6. With an ops bot and models in Delegates, open its *Model* menu, then another bot's.
    - [ ] The ops bot's has the Claude models and no tiers, and hovering says why. The other's has
          the tiers.
7. Leave the tab open for two minutes.
    - [ ] The Terminal shows no command.
8. Go to *Folders* and back to *Orca bots*, then press *Refresh*.
    - [ ] `bot list` runs once each time. The rows stay while Refresh runs.
9. Quit Orca and press *Refresh*. Then start Orca and press *Refresh*.
    - [ ] *Set up Orca first*, and hovering says it does not answer. After Orca starts, the rows are
          back without turning anything on.
10. Quit Spillover, open it again and open *Orca bots*. Then turn it off and open it once more.
    - [ ] It is still on, then still off.
11. With Herdr running: turn on *Herdr spaces*, with one space whose terminals are all in one folder
    and one with terminals in two.
    - [ ] The first has both menus. The second is its name only, and hovering says why.
12. Look at the page in light and dark, and at the narrowest window.

## 14. Your Claude accounts as delegate targets

Use two signed-in accounts with a few percent of their limits used, and a provider with a key.

1. Open *Delegates*, then *Routing*.
    - [ ] *Claude accounts* lists the signed-in accounts only, each off, with its cap at 70% and how
          much it used; an email is masked. `spillover delegate accounts` says the same.
2. Run `spillover delegate --tier quick "list the files here"` in a scratch folder.
    - [ ] It ran on the provider (`spillover delegate usage` counts a gateway call, no account run).
3. Switch both accounts on. Run the same command twice.
    - [ ] Both runs went to the account with more limit left, on Haiku: `spillover delegate usage`
          lists them under *Runs on your Claude accounts* by its name, and the row on the screen
          says *2 runs this week*.
    - [ ] *Sessions* never listed the runs while they ran, and no move or resume was recorded.
    - [ ] That account's chat list in Claude shows no new chat.
4. Set that account's cap below what it has used (the *Cap* menu, or `delegate accounts cap <name> 50`
   after using more than 50%).
    - [ ] Its row says it is at its cap; the next run goes to the other account.
5. Set both caps below their use.
    - [ ] The summary says runs go to the providers, and the next run does.
6. Pause delegating, then run once more. Resume.
    - [ ] The run is refused; nothing is counted. After resuming, runs go to the accounts again.
7. Ask a chat with Spillover's MCP server `delegates_status` and `delegate_spend`.
    - [ ] Both name the accounts by name, never by id or email.
8. Switch both accounts off.
    - [ ] Runs go to the providers; `~/.spillover/delegate/claude-accounts.json` is mode 600 and holds
          no email, key or token.

## 15. A tier folder's choice of account

- [ ] A folder set to a tier shows an *Accounts* chip beside its model, at *Folder's own account*;
      a folder on a Claude model or following the folders above shows none.
- [ ] *Folder's own account*, with that account switched on under Delegates and under its cap: a new
      chat there runs on the tier's Claude model on that account. Switch the account off: the next
      chat goes to the providers.
- [ ] *Any account with the most limit left*: the line under the choice says the chat's history stays
      on the account that ran it. A new chat starts on the switched-on account with the most limit
      left, and its history is under that account. It is not moved or stopped as misplaced.
- [ ] With *Any*, `claude --resume <id>` or `claude --continue` there stays on the account that holds
      the chat, not the one with the most limit left.
- [ ] *Off*: new chats run as before.
- [ ] `spillover delegate pause`: no choice starts a chat on an account.
- [ ] `spillover folder model <dir> --accounts any`, then `spillover folder model <dir>`, says so.
