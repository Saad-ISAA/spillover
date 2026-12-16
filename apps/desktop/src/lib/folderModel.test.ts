import { describe, expect, it } from "vitest";
import { folderModelArgs, listedFolders, modelChecked, modelLabel } from "./folderModel";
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
