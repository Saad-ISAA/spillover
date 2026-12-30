import { describe, expect, it } from "vitest";
import { autoArgs, choice, consequences, hint, limitLine, ticked } from "./autoAccounts";
import type { Account, AutoAccounts, Folder } from "./types";

const account = (id: string, organization = false, autoMovesAllowed = false, autoUnavailable = false): Account => ({
  id, name: id.toUpperCase(), isDefault: false, folders: [], history: [], statusline: false, running: 0, sameLoginAs: [],
  autoUnavailable, organization, autoMovesAllowed,
});
const limit = (accounts: Partial<AutoAccounts["accounts"][0]>[], more: Partial<AutoAccounts> = {}): AutoAccounts => ({
  folder: "/p", allFull: false, notes: [], ...more,
  accounts: accounts.map((a) => ({ id: "a", name: "A", organization: false, receivesMoves: true, full: false, ...a })),
});
const folder = (autoAccounts?: AutoAccounts, exact = "auto"): Folder => ({
  path: "/p", exact, resolution: { kind: "routed", profileId: "a", auto: true, fromUnassignedChoice: false }, assigned: true, recent: false, openIn: [], autoAccounts,
});
const all = [account("a", true), account("b", true), account("c")];

describe("the picker", () => {
  it("ticks every account until there is a choice", () => {
    expect(ticked(all)).toEqual(["a", "b", "c"]);
    expect(ticked(all, { autoAccounts: limit([{ id: "b" }, { id: "removed", problem: "removed" }]) })).toEqual(["b"]);
  });

  it("starts from the earlier choice when a folder goes back to Auto", () => {
    expect(ticked(all, { chosenAccounts: ["a", "b"] })).toEqual(["a", "b"]);
    expect(ticked(all, { chosenAccounts: ["a"], autoAccounts: undefined })).toEqual(["a"]);
  });

  it("saves every account as no limit, and some as their ids", () => {
    expect(choice(all, ["c", "b", "a"])).toBe("all");
    expect(choice(all, ["b", "a"])).toEqual(["a", "b"]);
    expect(autoArgs("/p", "all")).toEqual(["route", "set", "/p", "auto", "--accounts", "*"]);
    expect(autoArgs("/p", ["a", "b"])).toEqual(["route", "set", "/p", "auto", "--accounts", "a,b,"]);
    expect(autoArgs("/p", ["all"])).toEqual(["route", "set", "/p", "auto", "--accounts", "all,"]);
  });

  it("says which chosen accounts cannot take automatic moves", () => {
    expect(hint(account("a", true))).toContain("New chats only");
    expect(hint(account("a", true, true))).toBeUndefined();
    expect(hint(account("a", false, false, true))).toContain("Signed out");
    expect(hint(account("a"), limit([{ problem: "notInOrder" }]))).toContain("order");
  });

  it("says that open chats on other accounts move when idle, and warns when none may", () => {
    expect(consequences(all, ["a", "b", "c"], true)).toEqual([]);
    expect(consequences(all, [], true)).toEqual([]);
    const both = consequences(all, ["a", "b"], true);
    expect(both).toHaveLength(1);
    expect(both[0]).toMatchObject({ warn: true });
    expect(both[0].text).toContain("any of these accounts");
    expect(consequences(all, ["a", "c"], true)[0].text).toContain("when they are idle");
    expect(consequences(all, ["a", "c"], true)[1].text).toContain("into A.");
    expect(consequences(all, ["c"], false)).toHaveLength(1);
    expect(consequences(all, ["c"], false)[0].text).toContain("is off");
  });
});

describe("the line under a folder", () => {
  const now = new Date("2026-12-30T10:00:00Z");
  it("is there only for a folder with its own choice", () => {
    expect(limitLine(folder(), now)).toBeUndefined();
    expect(limitLine(folder(limit([{}]), undefined as unknown as string), now)?.text).toBe("Only A");
    expect(limitLine({ ...folder(limit([{}])), exact: undefined }, now)).toBeUndefined();
  });
  it("names what is wrong", () => {
    expect(limitLine(folder(limit([{}, { id: "b", name: "B", problem: "signedOut" }])), now)).toEqual({ text: "Only A, B · 1 ignored", warn: true });
    expect(limitLine(folder(limit([{ problem: "removed" }])), now)?.text).toContain("none can be used");
    expect(limitLine(folder(limit([{ full: true }], { allFull: true, roomAt: "2026-12-30T11:00:00Z" })), now)?.text).toContain("all full, room ");
  });
});
