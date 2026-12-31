// The tool servers (MCP) a folder's chats start without: what the picker shows and sends. The names
// and the warnings are the core's.
import { fmt } from "./fmt";
import type { FolderServersAnswer, LeftOutServers, ToolServer } from "./types";

export const ABOUT =
  "Chats started here, and in the folders below, run without the ticked ones. That saves the memory of their processes; chats there can't use their tools.";
export const OPEN_CHATS = "Chats already open keep their tool servers until you restart them.";

/** What to run for a choice. `accepted`: the picker showed the warnings of the ticked ones. */
export function leaveOutArgs(folder: string, names: string[] | undefined): string[] {
  const base = ["folder", "servers", folder];
  if (!names) return [...base, "--reset"];
  return names.length ? [...base, `--leave-out=${names.join(",")}`, "--yes"] : [...base, "--none"];
}

/** The menu item that opens the picker. */
export function menuTitle(left: LeftOutServers | undefined): string {
  return left?.leaveOut.length ? `Leave out tool servers (${left.leaveOut.length})…` : "Leave out tool servers…";
}

/** For the tooltip of the folder's account. */
export function leftOutLine(folder: string, left: LeftOutServers | undefined): string {
  if (!left?.leaveOut.length) return "";
  return ` Chats start without these tool servers: ${left.leaveOut.join(", ")}${left.setOn === folder ? "" : ` (from ${fmt.shortFolder(left.setOn)})`}.`;
}

/** Beside a server's name: where it comes from, and when leaving it out saves nothing. */
export function origin(s: ToolServer): string {
  if (!s.from) return "Not set up here now";
  const from = s.from[0].toUpperCase() + s.from.slice(1);
  return s.process ? from : `${from} · remote, so leaving it out saves no memory`;
}

/** For the folder's MCP menu: servers whose name the normal setup has too (as `ToolServers.ownToo`). */
export function ownToo(names: string[] | undefined): string | undefined {
  if (!names?.length) return undefined;
  return names.length === 1
    ? `${names[0]} is also in your own setup. While it is off under MCP, chats start your own.`
    : `${names.join(", ")} are also in your own setup. While one is off under MCP, chats start your own.`;
}

/** Where the ticks come from, when it is not this folder. */
export function inherited(a: FolderServersAnswer): string | undefined {
  return a.choice && !a.choice.own ? `This folder follows ${fmt.shortFolder(a.choice.setOn)}. Saving gives it a choice of its own.` : undefined;
}
