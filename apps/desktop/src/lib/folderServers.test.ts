import { describe, expect, it } from "vitest";
import { inherited, leaveOutArgs, leftOutLine, menuTitle, origin, ownToo } from "./folderServers";

const left = (leaveOut: string[], setOn = "/work/shop") => ({ leaveOut, setOn, own: setOn === "/work/shop" });

describe("leaving out tool servers", () => {
  it("sends the names in one argument, nothing ticked as such, and a reset", () => {
    expect(leaveOutArgs("/work/shop", ["maps", "plugin:notes:search"])).toEqual(["folder", "servers", "/work/shop", "--leave-out=maps,plugin:notes:search", "--yes"]);
    // A name can look like an option: it stays a value.
    expect(leaveOutArgs("/work/shop", ["--none"])[3]).toBe("--leave-out=--none");
    expect(leaveOutArgs("/work/shop", [])).toEqual(["folder", "servers", "/work/shop", "--none"]);
    expect(leaveOutArgs("/work/shop", undefined)).toEqual(["folder", "servers", "/work/shop", "--reset"]);
  });

  it("says how many are left out, and where that comes from", () => {
    expect(menuTitle(undefined)).toBe("Leave out tool servers…");
    expect(menuTitle(left(["a", "b"]))).toBe("Leave out tool servers (2)…");
    expect(leftOutLine("/work/shop", left([]))).toBe("");
    expect(leftOutLine("/work/shop", left(["a", "b"]))).toContain("without these tool servers: a, b.");
    expect(leftOutLine("/work/shop/api", left(["a"]))).toContain("(from /work/shop)");
    expect(inherited({ folder: "/work/shop", servers: [], choice: left(["a"]) })).toBeUndefined();
    expect(inherited({ folder: "/work/shop", servers: [], choice: left(["a"], "/work") })).toContain("follows /work");
  });

  it("keeps a folder's name as it is", () => {
    expect(origin({ name: "a", from: "the .mcp.json of shop-app", process: true })).toBe("The .mcp.json of shop-app");
  });

  it("says when a server turned off under MCP starts from the normal setup", () => {
    expect(ownToo(undefined)).toBeUndefined();
    expect(ownToo(["crm"])).toBe("crm is also in your own setup. While it is off under MCP, chats start your own.");
    expect(ownToo(["crm", "wiki"])).toContain("crm, wiki are also in your own setup.");
  });

  it("says when leaving one out saves nothing", () => {
    expect(origin({ name: "a", from: "your setup", process: true })).toBe("Your setup");
    expect(origin({ name: "a", from: "your setup", process: false })).toContain("saves no memory");
    expect(origin({ name: "a", process: false })).toBe("Not set up here now");
  });
});
