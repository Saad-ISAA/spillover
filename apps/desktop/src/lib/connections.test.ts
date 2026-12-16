import { describe, expect, it } from "vitest";
import { connectArgs, connectResult, movableChats, moveResult, reportSummary, reportTone, settingNote } from "./connections";
import type { ConnectionReport, ConnectionMoveRecord } from "./types";

const out = (code: number, stdout: string, stderr = "") => ({ ok: code === 0, code, stdout, stderr });

const herdr: ConnectionReport = {
  tool: "herdr", reachable: true, version: "0.1.23",
  settings: [
    { key: "hc", label: "hc command", value: "/Users/u/.local/bin/hc", source: "found" },
    { key: "socket", label: "Core socket", source: "found" },
  ],
  spaces: [{
    id: "app", name: "app", folder: "/w/app",
    account: { profileId: "work", name: "work", source: "route", routeFolder: "/w/app" },
    chats: [
      { id: "t1", title: "Docs", tab: "docs", kind: "claude", folder: "/w/app", state: "idle", movable: true },
      { id: "t2", title: "shell", tab: "shell", kind: "bash", folder: "/w/app", state: "idle", movable: false },
      { id: "t3", title: "Tests", tab: "docs", kind: "claude", folder: "/w/app", state: "working", movable: false },
    ],
  }],
  bots: [],
};

const record: ConnectionMoveRecord = {
  id: "m1", conversationId: "c", folder: "/w/app", herdrTerminal: "t1", title: "Docs", claudeOptions: [],
  account: "work", forced: false, status: "moved", startedAt: "2026-12-15T00:00:00Z",
};

describe("connectArgs", () => {
  it("checks read-only without saving anything", () => {
    expect(connectArgs("herdr", { hc: "/x" }, true)).toEqual(["connect", "herdr", "--check", "--json"]);
  });
  it("sends only the changed fields, an emptied one empty, in a fixed order", () => {
    expect(connectArgs("orca", { cli: " /opt/orca-ide ", data: "" })).toEqual(["connect", "orca", "--data=", "--cli=/opt/orca-ide", "--json"]);
    expect(connectArgs("herdr", { bogus: "1" })).toEqual(["connect", "herdr", "--json"]);
  });
});

describe("connectResult", () => {
  it("reads a reachable report and an unreachable one (exit 1) alike", () => {
    expect(connectResult(out(0, JSON.stringify(herdr)))).toEqual({ kind: "report", report: herdr });
    const down = { ...herdr, reachable: false, reason: "herdr-core did not answer", spaces: [] };
    expect(connectResult(out(1, JSON.stringify(down)))).toEqual({ kind: "report", report: down });
  });
  it("shows a refused choice and a crash as failures", () => {
    expect(connectResult(out(4, JSON.stringify({ error: "Herdr's hc must be an absolute path." }))))
      .toEqual({ kind: "failed", message: "Herdr's hc must be an absolute path." });
    expect(connectResult(out(2, "", "error: usage"))).toEqual({ kind: "failed", message: "usage" });
  });
});

describe("moveResult", () => {
  it("reads a move, a rollback, a busy chat and a refusal", () => {
    expect(moveResult(out(0, JSON.stringify(record)))).toEqual({ kind: "moved", record, message: "Docs now runs in Orca on work." });
    const left = { ...record, warning: "Herdr did not remove its old tab t1; close it there." };
    expect(moveResult(out(0, JSON.stringify(left))))
      .toEqual({ kind: "moved", record: left, message: "Docs now runs in Orca on work. Herdr did not remove its old tab t1; close it there." });
    const back = { ...record, status: "rolledBack", reason: "Orca did not open a terminal; the chat was resumed in its Herdr terminal." };
    expect(moveResult(out(1, JSON.stringify(back)))).toMatchObject({ kind: "rolledBack", message: back.reason });
    expect(moveResult(out(3, JSON.stringify({ outcome: "busy", message: "The chat is working." }))))
      .toEqual({ kind: "busy", message: "The chat is working." });
    expect(moveResult(out(4, JSON.stringify({ outcome: "refused", message: "Start Orca first." }))))
      .toEqual({ kind: "refused", message: "Start Orca first." });
    expect(moveResult(out(-1, "", "spawn failed"))).toEqual({ kind: "refused", message: "spawn failed" });
  });
});

describe("listing", () => {
  it("offers only Herdr's Claude chats with a folder to move", () => {
    expect(movableChats(herdr).map((m) => [m.space, m.chat.id])).toEqual([["app", "t1"], ["app", "t3"]]);
    const noFolder = { ...herdr.spaces[0], chats: [{ ...herdr.spaces[0].chats[0], folder: undefined }] };
    expect(movableChats({ ...herdr, spaces: [noFolder] })).toEqual([]);
    expect(movableChats({ ...herdr, tool: "orca" })).toEqual([]);
    expect(movableChats({ ...herdr, reachable: false })).toEqual([]);
  });
  it("says what was found and where it came from", () => {
    expect(settingNote(herdr.settings[0])).toBe("/Users/u/.local/bin/hc (found automatically)");
    expect(settingNote(herdr.settings[1])).toBe("Herdr's default socket");
    expect(settingNote({ key: "cli", label: "orca-ide", source: "missing" })).toBe("not found");
  });
  it("sums up a report", () => {
    expect(reportSummary(herdr)).toBe("Herdr 0.1.23 is reachable: 1 space, 3 chats.");
    expect(reportSummary({ ...herdr, tool: "orca", version: undefined, bots: [{ id: "b", name: "B", agent: "claude", paused: false, chats: 1 }] }))
      .toBe("Orca is reachable: 1 workspace, 3 chats, 1 bot.");
    expect(reportSummary({ ...herdr, reachable: false, reason: "hc was not found" })).toBe("Herdr is not reachable: hc was not found.");
  });
});

describe("a tool that is not installed", () => {
  const none = (tool: "herdr" | "orca", more: Partial<ConnectionReport> = {}): ConnectionReport =>
    ({ tool, reachable: false, reason: "was not found", settings: [], spaces: [], bots: [], ...more });
  it("is not found and neutral, each tool by itself", () => {
    expect((["herdr", "orca"] as const).map((t) => reportSummary(none(t, { notFound: true })))).toEqual(["Herdr: not found", "Orca: not found"]);
    expect(reportTone(none("herdr", { notFound: true }))).toBe("neutral");
    expect(reportTone(none("orca", { reachable: true, notFound: false }))).toBe("positive");
    expect(reportTone(undefined)).toBe("neutral");
  });
  it("is told by the field, so one that does not answer or a wrong chosen path stays an error", () => {
    for (const reason of ["herdr-core did not answer", "/gone/hc is not an executable file", "was not found"]) {
      const r = none("herdr", { notFound: false, reason });
      expect(reportTone(r)).toBe("negative");
      expect(reportSummary(r)).toBe(`Herdr is not reachable: ${reason}.`);
    }
  });
});
