import type { McpServerState } from "./types";

/** What the MCP servers page says about Spillover's own server: two short lines and, when
 *  something is not set up, the command that sets it up. */
export function mcpServerNote(s: McpServerState | undefined): { installed: string; opsBot: string; command?: string } {
  if (!s) return { installed: "This version of Spillover has no MCP server of its own.", opsBot: "" };
  const installed = s.installed
    ? "Installed: every account's chats can ask Spillover which account they are on, what is left and when it runs out (read-only)."
    : "Not installed: chats can't ask Spillover about accounts and limits yet.";
  const opsBot = s.opsBot
    ? `Ops bot: ${s.opsBot}. Only this bot can move chats or change settings through it.`
    : "No ops bot: no bot can change anything through it.";
  const command = !s.installed ? "spillover mcp-server install" : !s.opsBot ? "spillover mcp-server ops-bot <bot name>" : undefined;
  return { installed, opsBot, command };
}
