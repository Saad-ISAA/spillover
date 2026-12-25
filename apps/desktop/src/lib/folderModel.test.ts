import { describe, expect, it } from "vitest";
import { accountsHelp, accountsLabel, accountsOf, folderAccountsArgs, folderModelArgs, listedFolders, modelChecked, modelLabel, showsAccounts } from "./folderModel";
import type { Folder, RunsOn } from "./types";

const on = (r: Partial<RunsOn>): RunsOn => ({ setting: "usual", viaMainRepository: false, gateway: false, summary: "", ...r });
const folder = (path: string, f: Partial<Folder>): Folder => ({
  path, assigned: false, recent: false, openIn: [], resolution: { kind: "unrouted", auto: false, fromUnassignedChoice: false }, ...f,
});
const choices = [{ id: "usual", title: "Claude as usual" }, { id: "haiku", title: "Claude Haiku" }, { id: "tier:quick", title: "Quick tier", warning: "goes to others" }];

describe("what a folder's chats run on", () => {
  it("names the setting on the chip", () => {
    expect(modelLabel(on({}), choices)).toBe("Model: as usual");
    expect(modelLabel(on({ setting: "haiku" }), choices)).toBe("Model: Haiku");
    expect(modelLabel(on({ setting: "tier:quick" }), choices)).toBe("Model: Quick tier");
  });
  it("ticks only what is set on the folder itself", () => {
    expect(modelChecked(on({}), "/a", "usual")).toBe(false);
    expect(modelChecked(on({ setting: "usual", setOn: "/a" }), "/a", "usual")).toBe(true);
    expect(modelChecked(on({ setting: "haiku", setOn: "/a" }), "/a/b", "haiku")).toBe(false);
  });
  it("runs the command line, and says yes to a tier only when the person did", () => {
    expect(folderModelArgs("/a", "haiku")).toEqual(["folder", "model", "/a", "haiku"]);
    expect(folderModelArgs("/a", "tier:quick")).toEqual(["folder", "model", "/a", "--tier", "quick"]);
    expect(folderModelArgs("/a", "tier:quick", true)).toEqual(["folder", "model", "/a", "--tier", "quick", "--yes"]);
    expect(folderModelArgs("/a", undefined)).toEqual(["folder", "model", "/a", "--reset"]);
  });
  it("lists folders with only a model set, once", () => {
    const a = folder("/a", { assigned: true });
    const m = folder("/m", { recent: true, runsOn: on({ setting: "haiku", setOn: "/m" }) });
    const below = folder("/m/b", { recent: true, runsOn: on({ setting: "haiku", setOn: "/m" }) });
    const l = listedFolders([a, m, below]);
    expect(l.set.map((f) => f.path)).toEqual(["/a", "/m"]);
    expect(l.recent.map((f) => f.path)).toEqual(["/m/b"]);
  });
});

describe("which Claude accounts a tier's chats may start on", () => {
  const tier = { setting: "tier:quick", setOn: "/w", viaMainRepository: false, gateway: true, summary: "Quick tier", opsBot: false };

  it("is offered only on a folder whose own setting is a tier", () => {
    expect(showsAccounts(tier, "/w")).toBe(true);
    expect(showsAccounts(tier, "/w/below")).toBe(false);
    expect(showsAccounts({ ...tier, setting: "haiku" }, "/w")).toBe(false);
    expect(showsAccounts(undefined, "/w")).toBe(false);
  });

  it("reads a folder set before there was a choice as its own account", () => {
    expect(accountsOf(tier)).toBe("own");
    expect(accountsLabel(tier)).toBe("Accounts: folder's own");
    expect(accountsLabel({ ...tier, accounts: "any" })).toBe("Accounts: any");
    expect(accountsHelp({ ...tier, accounts: "any", account: "Work" })).toContain("Now: Work.");
  });

  it("asks the command line for the choice alone", () => {
    expect(folderAccountsArgs("/w", "any")).toEqual(["folder", "model", "/w", "--accounts", "any"]);
  });
});
