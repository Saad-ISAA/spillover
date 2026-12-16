# Spillover panel for Orca

A sidebar panel and a status bar item for the Orca desktop app. They show what Spillover knows about your Claude accounts, on this computer or on another one you pick, and follow the workspace you have focused:

- **Delegate gateway:** up or down, for how long, and when and why it last restarted.
- **Limits:** what is left on each account, when it resets and whether it runs out first at the current rate.
- **Usage:** tokens per Orca bot and per account over the last week.
- **Moves and resumes:** chats moved between accounts, stopped at a limit and continued.
- **Delegate savings:** tokens that ran on other providers' models, split into day and night.

**It only reads.** It has no buttons that change anything. Spillover lets one bot act, the ops bot you name, and refuses everyone else, this plugin included. To move a chat, change a folder's account or pause delegates, ask the Spillover ops bot.

## What you need

- The Orca desktop app, 1.4.259 or newer. Plugins don't run on a headless `orca serve` host or on the phone.
- Spillover 0.1.29 or newer on each computer you want to see.
- At least one workspace on this computer, open in Orca. The plugin's short-lived terminals open there.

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

## Set it up

Open the panel and pick any workspace on this computer. Each check opens a terminal there for a few seconds. That is all you need to see this computer. The same settings are under the plugin in Settings → Plugins:

| Setting | What to enter |
| --- | --- |
| Workspace | Any workspace on this computer: its name, path or id |
| Reach Spillover over SSH | The other computer you pick, as `user@host`. Empty to see only this computer |
| Spillover command | `spillover`, or a full path if it isn't found. It is used on both computers; `~/…` is the home folder on each |
| Minutes between checks | 5 by default, from 1 to 120 |

## Which computer it shows

| The focused workspace | Shown |
| --- | --- |
| Is on this computer for certain: Orca lists it once, as local | This computer |
| Anything else: on another host, missing from Orca's list, listed twice, the list cut short or failed, or nothing focused | The computer you picked |
| Anything else, and you picked none | This computer, with a note that no other one is picked |

**Why a pick:** Orca tells a plugin which workspace is focused but not which computer it is on, and it leaves the workspaces of a Remote Orca Server out of the list. The plugin can only be certain about this computer. With several remote computers it can't tell them apart: it shows your pick for all of them.

The panel, the status bar item and **Spillover: Refresh now** always name the computer the numbers are from. The panel and the command also say why, for example `Numbers from user@host, your pick. The focused workspace is not in Orca's list, so it is unknown where it is.`

When you switch, the old numbers go at once and answers that arrive late are dropped. Numbers read less than one check ago come back when you return to a computer, with their age. If a computer can't be read, the panel says so and names it. It never shows the other one instead.

**Known gap:** if a workspace on a remote server has the very same id as one on this computer, Orca's list shows only the local one, and the plugin takes it for local. The label still names the computer the numbers are from.

### Pick another computer

1. In a terminal on your Mac, run `ssh user@host`. The first time, compare the key it shows with the computer's own and accept it. After that it must connect **without asking for anything**: the check never asks for a password or passphrase, so use a key that is in your ssh agent or Keychain.
2. In Settings → Plugins, set **Reach Spillover over SSH** to the same `user@host`, or to a host from your `~/.ssh/config`. Only letters, digits, dots, dashes and underscores are allowed; a port or other options belong in your ssh config.
3. Focus a workspace on that computer. The panel names `user@host`.
4. If the panel says Spillover was not found, set **Spillover command** to a full path that works on both computers. A command over SSH often searches fewer folders than a terminal, so the check also looks in `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin`.

Each check makes one SSH connection. It leaves host key checking to your own ssh config, forwards no agent, ports or display, and gives up after 10 seconds if the machine doesn't answer.

If you had a script of your own under **Spillover command** that runs ssh, clear it when you use this setting.

## How it reads

For each check the plugin opens a background terminal called "Spillover check" in the workspace you set, runs one command and closes the terminal when the answer is in, after a few seconds. If Orca can't close it, the terminal ends by itself a minute later. It never reads or types into another terminal.

The command runs `spillover version`, `spillover mcp-server status`, `spillover mcp-server call` for `usage`, `limit_forecast`, `moves_timeline` and `delegate_spend`, and `spillover delegate gateway status --json`. The answer is compressed, so the terminal shows no account details. It starts with a space, which keeps it out of the shell's history where the shell skips such lines (bash on most Linux systems; zsh with `setopt HIST_IGNORE_SPACE`).

If a check fails, the panel says what went wrong and when it last worked, and takes the old numbers down.

Nothing is sent anywhere else and nothing is stored, apart from the settings. Spillover masks email addresses and account ids before it answers. Its answers hold no chat text, chat titles, tokens or keys, and the panel shows only the last part of a folder's path.

## What it may do

Orca asks you to approve this list. The plugin is also a program of its own on your Mac, with your user's access, as every Orca plugin with a worker is.

| Access | Why |
| --- | --- |
| `workspace:read` | See which workspace is focused and whether it is on this computer, and list workspaces for you to pick from |
| Event `workspace.changed` | Hear at once that the focus moved. It is part of `workspace:read`, but Orca asks again when it is added |
| `terminal:send` | Open its own terminal with the command, and close it |
| `terminal:read` | Read that terminal's answer |
| `settings:own` | Read its settings, and save the workspace you pick in the panel |

Over SSH the check uses your own `ssh` command, with your keys and config.

**Open panel** runs `orca plugin open` on your Mac, because Orca gives plugins no other way to show a panel. If that fails, it tells you where to click.

## Update or remove

```sh
git pull
orca plugin update local.spillover     # copies the folder again; asks for approval if it wants new access
orca plugin uninstall local.spillover  # removes the plugin and its approval
```

An update that adds a setting, a command or access stops with `approval_required` and leaves the old version running. Read the list, then run the command Orca prints with its new `--approve` fingerprint. Changing a setting's value never needs approval.

## When it doesn't work

| The panel says | Do this |
| --- | --- |
| Pick a workspace on this computer | The one in the settings is elsewhere. Pick another; the computer you see is set by **Reach Spillover over SSH** |
| Couldn't use a terminal on this computer, Couldn't check … | Orca could not open a terminal or list its workspaces. Refresh; if it stays, restart Orca |
| Spillover not found on that machine | Install it there, or set its full path |
| Spillover is too old on that machine | It has no `mcp-server` command, or not the tools the panel reads. Update it to 0.1.29 or newer |
| Spillover answers with errors | It is new enough, but every question failed. Run `spillover mcp-server call usage` there to see why |
| This computer doesn't know … yet | Run `ssh user@host` yourself once, check the key and accept it |
| The host key of … has changed | Stop. Ask whoever runs the machine whether its key really changed before you trust the new one |
| … refused the sign-in | `ssh user@host` must connect without asking. Add your key to the ssh agent |
| No machine found for …, Couldn't reach … | Check the name, the network, the VPN, and that SSH runs there |
| The connection to … dropped | Refresh |
| SSH to … failed | Run `ssh user@host` in a terminal to see the reason |
| No answer from … | The check took over 90 seconds. Run `spillover mcp-server call usage` there to see if it is slow |
| Couldn't read the answer | Refresh. If it stays, see `orca plugin logs local.spillover` |

## Work on it

There is no build step: Orca runs the TypeScript as it is.

```sh
node --test 'integrations/orca-plugin/test/*.test.ts'  # anywhere with Node 22.18 or newer
orca plugin test integrations/orca-plugin              # also the panel and worker; needs the desktop app
orca plugin validate integrations/orca-plugin
orca plugin types integrations/orca-plugin             # typings for your editor
```
