import { describe, expect, it } from "vitest";
import { mcpServerNote } from "./mcpServer";

describe("Spillover's own MCP server note", () => {
  it("says it is not installed, and how to install it", () => {
    const n = mcpServerNote({ installed: false, opsBot: null });
    expect(n.installed).toContain("Not installed");
    expect(n.opsBot).toContain("No ops bot");
    expect(n.command).toBe("spillover mcp-server install");
  });
  it("names the ops bot once one is set", () => {
    const n = mcpServerNote({ installed: true, opsBot: "Ops Bot" });
    expect(n.installed).toContain("read-only");
    expect(n.opsBot).toBe("Ops bot: Ops Bot. Only this bot can move chats or change settings through it.");
    expect(n.command).toBeUndefined();
  });
  it("points at the ops bot command when only that is missing", () => {
    expect(mcpServerNote({ installed: true }).command).toBe("spillover mcp-server ops-bot <bot name>");
  });
  it("copes with an older core that does not report it", () => {
    expect(mcpServerNote(undefined).opsBot).toBe("");
  });
});
