import { describe, expect, it } from "vitest";
import { shareLocalArgs, shareLocalLabel, sharedLocalMessage } from "./mcpLocal";
import type { McpLocalServer } from "./types";

const stdio: McpLocalServer = {
  name: "notes",
  folder: "/Users/someone/code/site",
  kind: "stdio",
  signsInOnce: false,
  hint: "notes is set only for ~/code/site in your normal setup and won't reach other accounts",
  confirm: "'notes' will move out of ~/code/site into your user setup.",
};
const http: McpLocalServer = { ...stdio, name: "wiki", kind: "http", signsInOnce: true };

describe("folder-only MCP servers", () => {
  it("shares one by name and folder, confirmed", () => {
    expect(shareLocalArgs(stdio)).toEqual(["local", "--share", "notes", "--folder", "/Users/someone/code/site", "--yes"]);
  });
  it("names the action by what it does", () => {
    expect(shareLocalLabel(stdio)).toBe("Make available everywhere…");
    expect(shareLocalLabel(http)).toBe("Sign in once for all…");
    expect(sharedLocalMessage(stdio)).toContain("every folder");
    expect(sharedLocalMessage(http)).toContain("signs in once");
  });
});
