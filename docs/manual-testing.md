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

- [ ] The main window opens by itself with the *Getting started* checklist.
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

## 3. Folders

- [ ] *Folders → Assign a folder… → Work…* → choose project folder X.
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

- [ ] *Folders* → a folder's *Model* → Claude Haiku. A new chat there, and in a folder inside it,
      runs on Haiku; one elsewhere does not.
- [ ] With models set up in Delegates, choosing a tier first names the providers and asks. Cancel
      changes nothing.
- [ ] A tier folder's new chat runs on the tier's model. After `spillover delegate pause` the next
      one runs on the tier's Claude model, and the page says why.
- [ ] *Follow the folders above* returns the folder to what the folder above it has.

## 12. The Orca panel follows the focused workspace

You need a Mac with the Orca desktop app and Spillover, and a second computer, `user@host`, that runs
Spillover and a Remote Orca Server this Orca is paired with. The examples use a workspace `garden` on
the Mac and a workspace `orchard` on `user@host`. The two computers need different numbers, such as
different account names.

Set up:

1. Run `ssh user@host true` on the Mac. It must end without asking for anything.
2. Run `orca plugin install "$PWD/integrations/orca-plugin"`, or `orca plugin update local.spillover`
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
