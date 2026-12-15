# Spillover panel for Orca

A sidebar panel and a status bar item for the Orca desktop app. They show what Spillover knows about your Claude accounts, on this computer or on another machine Orca is connected to:

- **Delegate gateway:** up or down, for how long, and when and why it last restarted.
- **Limits:** what is left on each account, when it resets and whether it runs out first at the current rate.
- **Usage:** tokens per Orca bot and per account over the last week.
- **Moves and resumes:** chats moved between accounts, stopped at a limit and continued.
- **Delegate savings:** tokens that ran on other providers' models, split into day and night.

**It only reads.** It has no buttons that change anything. Spillover lets one bot act, the ops bot you name, and refuses everyone else, this plugin included. To move a chat, change a folder's account or pause delegates, ask the Spillover ops bot.

## What you need

- The Orca desktop app, 1.4.259 or newer. Plugins don't run on a headless `orca serve` host or on the phone.
- Spillover 0.1.29 or newer on the machine you want to see.
- At least one workspace on that machine, open in Orca.

## Install on a Mac

The command is `orca` on a Mac and `orca-ide` on Linux. If your terminal doesn't find it, install the command line tool from Orca's settings.

1. Get this repository on the Mac and go into it.
2. If you have never used plugins in Orca, turn them on: `orca plugin system on`, or **Turn on plugins** in Settings → Plugins.
3. Ask to install the plugin. Nothing is installed yet:

   ```sh
   orca plugin install "$PWD/integrations/orca-plugin"
   ```

   Orca answers `approval_required`, lists what the plugin may do and prints the same command with `--approve` and a fingerprint.
4. Compare the list with [What it may do](#what-it-may-do), then run the command Orca printed:

   ```sh
   orca plugin install "$PWD/integrations/orca-plugin" --approve <fingerprint>
   ```

5. Check it: `orca plugin list` shows `local.spillover` as running.

The panel is behind the gauge icon in the right sidebar. The status bar item is at the bottom right, for example `Default 73% left · gateway up`; press it to open the panel. The command palette has **Spillover: Open panel** and **Spillover: Refresh now**.

## Point it at your machine

Open the panel and pick a workspace on the machine where Spillover runs. Workspaces on other machines come first. That is all most people need. The same settings are under the plugin in Settings → Plugins:

| Setting | What to enter |
| --- | --- |
| Workspace | Any workspace on that machine: its name, path or id |
| Host | Only if two machines have a workspace with the same name: `local`, or the host id the panel's list shows, such as `runtime:…` |
| Spillover command | `spillover`, or its full path if a new terminal there doesn't find it. `~/…` works |
| Minutes between checks | 5 by default, from 1 to 120 |

## How it reads

For each check the plugin opens a background terminal called "Spillover check" in that workspace, runs one command and closes the terminal when the answer is in, after a few seconds. If Orca can't close it, the terminal ends by itself a minute later. It never reads or types into another terminal.

The command runs `spillover version`, `spillover mcp-server call` for `usage`, `limit_forecast`, `moves_timeline` and `delegate_spend`, and `spillover delegate gateway status --json`. The answer is compressed, so the terminal shows no account details. It starts with a space, which keeps it out of the shell's history where the shell skips such lines (bash on most Linux systems; zsh with `setopt HIST_IGNORE_SPACE`).

If a check fails, the panel says what went wrong and when it last worked, and takes the old numbers down.

Nothing is sent anywhere else and nothing is stored, apart from the settings. Spillover masks email addresses and account ids before it answers. Its answers hold no chat text, chat titles, tokens or keys, and the panel shows only the last part of a folder's path.

## What it may do

Orca asks you to approve this list. The plugin is also a program of its own on your Mac, with your user's access, as every Orca plugin with a worker is.

| Access | Why |
| --- | --- |
| `workspace:read` | Find the workspace you chose, and list workspaces for you to pick from |
| `terminal:send` | Open its own terminal with the command, and close it |
| `terminal:read` | Read that terminal's answer |
| `settings:own` | Read its settings, and save the workspace you pick in the panel |

**Open panel** runs `orca plugin open` on your Mac, because Orca gives plugins no other way to show a panel. If that fails, it tells you where to click.

## Update or remove

```sh
git pull
orca plugin update local.spillover     # copies the folder again; asks for approval if it wants new access
orca plugin uninstall local.spillover  # removes the plugin and its approval
```

## When it doesn't work

| The panel says | Do this |
| --- | --- |
| Couldn't reach that machine | Check in Orca that the host is connected, then refresh |
| Spillover not found on that machine | Install it there, or set its full path |
| Spillover is too old on that machine | Update it to 0.1.29 or newer |
| No answer from that machine | The check took over 90 seconds. Run `spillover mcp-server call usage` there to see if it is slow |
| Couldn't read the answer | Refresh. If it stays, see `orca plugin logs local.spillover` |

## Work on it

There is no build step: Orca runs the TypeScript as it is.

```sh
node --test 'integrations/orca-plugin/test/*.test.ts'  # anywhere with Node 22.18 or newer
orca plugin test integrations/orca-plugin              # also the panel and worker; needs the desktop app
orca plugin validate integrations/orca-plugin
orca plugin types integrations/orca-plugin             # typings for your editor
```
