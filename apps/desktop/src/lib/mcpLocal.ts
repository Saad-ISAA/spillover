import type { McpLocalServer } from "./types";

/** The `spillover mcp` arguments that share a folder-only server, after the user said yes. */
export function shareLocalArgs(s: McpLocalServer): string[] {
  return ["local", "--share", s.name, "--folder", s.folder, "--yes"];
}

/** The button for a folder-only server. */
export function shareLocalLabel(s: McpLocalServer): string {
  return s.signsInOnce ? "Sign in once for all…" : "Make available everywhere…";
}

/** What the app says once it is shared. */
export function sharedLocalMessage(s: McpLocalServer): string {
  return s.signsInOnce
    ? `${s.name} now signs in once for every account in its folder. Sign it in next if it asks.`
    : `${s.name} now loads in every folder. Restart open chats to give them it.`;
}
