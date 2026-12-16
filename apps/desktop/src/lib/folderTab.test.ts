import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { countRows, firstRows, shownTab, tabAnswer } from "./folderTab";
import { modelHelp, offeredModels } from "./folderModel";
import type { FolderTab, RunsOn } from "./types";

// The real app state over a made-up `spillover`: every command it runs is in `ran`.
const { ran, answers } = vi.hoisted(() => ({ ran: [] as string[][], answers: { next: undefined as undefined | ((args: string[]) => unknown) } }));
vi.mock("@tauri-apps/api/core", () => ({
  invoke: async (name: string, o?: { args: string[] }) => {
    if (name !== "run_cli" || !o) return {};
    ran.push(o.args);
    const out = await answers.next?.(o.args);
    return out ?? { ok: false, code: 1, stdout: "", stderr: "" };
  },
}));
vi.mock("@tauri-apps/api/event", () => ({ emit: async () => {}, listen: async () => () => {} }));
vi.mock("@tauri-apps/plugin-dialog", () => ({ ask: async () => false, open: async () => null }));

const kept = new Map<string, string>();
vi.stubGlobal("localStorage", { getItem: (k: string) => kept.get(k) ?? null, setItem: (k: string, v: string) => void kept.set(k, v) });

const bot = "/h/.orca/bots/reviewer";
const listed: FolderTab = { tool: "orca", setUp: true, groups: [{ rows: [{ name: "Reviewer", folder: bot }] }] };
const say = (answer: unknown, code = 0) => ({ ok: code === 0, code, stdout: JSON.stringify(answer), stderr: "" });
/** Commands that reach Orca or Herdr. */
const tools = () => ran.filter((a) => a[0] === "connect" && a[1] !== "moves").map((a) => a.join(" "));
const states = () => ran.filter((a) => a[0] === "state");

async function fresh() {
  vi.resetModules();
  return (await import("./app.svelte")).app;
}

beforeEach(() => {
  ran.length = 0;
  kept.clear();
  answers.next = (args) => (args[0] === "connect" ? say(args[3] === "on" ? listed : { tool: args[1], setUp: true }) : undefined);
});
afterEach(() => vi.useRealTimers());

describe("the tabs of Folders & bots", () => {
  it("opens on Folders, with both tabs off, and runs nothing", async () => {
    const app = await fresh();
    expect(app.tab("folders", "folders")).toBe("folders");
    expect(app.folderTabOn).toEqual({ orca: false, herdr: false });
    expect(ran).toEqual([]);
  });

  it("asks only whether the tool is set up while off, for its own tab only", async () => {
    const app = await fresh();
    await app.askFolderTab("orca");
    expect(tools()).toEqual(["connect orca --tab off --json"]);
    expect(shownTab(app.folderTabs.orca.answer, false).kind).toBe("off");
  });

  it("runs only the list while on, reads its folders from the state, and remembers the switch", async () => {
    let app = await fresh();
    await app.setFolderTab("orca", true);
    expect(tools()).toEqual(["connect orca --tab on --json"]);
    expect(states()).toEqual([["state", "--json", bot]]);
    app = await fresh();
    expect(app.folderTabOn).toEqual({ orca: true, herdr: false });
    ran.length = 0;
    await app.setFolderTab("orca", false);
    expect(ran).toEqual([]);
    expect((await fresh()).folderTabOn.orca).toBe(false);
  });

  it("shows the set-up line when a tool that is on does not answer, keeps the switch, and has the rows back later", async () => {
    const app = await fresh();
    await app.setFolderTab("orca", true);
    const works = answers.next;
    answers.next = () => say({ tool: "orca", setUp: false, reason: "not answering" }, 1);
    await app.askFolderTab("orca");
    expect(shownTab(app.folderTabs.orca.answer, app.folderTabOn.orca)).toEqual({ kind: "setUpFirst", reason: "not answering" });
    expect(app.folderTabOn.orca).toBe(true);
    expect(kept.get("orcaTabOn")).toBe("true");
    answers.next = works;
    await app.askFolderTab("orca");
    expect(shownTab(app.folderTabs.orca.answer, app.folderTabOn.orca).kind).toBe("rows");
  });

  it("runs nothing on the timer or when a row is set, also with a tab open", async () => {
    vi.useFakeTimers();
    const app = await fresh();
    await app.setFolderTab("orca", true);
    ran.length = 0;
    app.start("main");
    await vi.advanceTimersByTimeAsync(30_000 * 12);
    expect(states().length).toBeGreaterThan(10);
    await app.setFolderModel(bot, "haiku");
    await app.assign(bot, "work");
    await app.unassign(bot);
    app.stop();
    expect(tools()).toEqual([]);
    // The rows' folders stay in the state, so their menus stay right.
    expect(states().every((a) => a[2] === bot)).toBe(true);
  });

  it("drops an answer that comes after the tab was left or switched off", async () => {
    const app = await fresh();
    let arrive: (() => void)[] = [];
    answers.next = (args) => (args[0] === "connect" ? new Promise((r) => arrive.push(() => r(say(listed)))) : undefined);
    const left = app.askFolderTab("orca");
    app.leaveFolderTab("orca");
    arrive.forEach((f) => f());
    await left;
    expect(app.folderTabs.orca.answer).toBeUndefined();

    arrive = [];
    const switched = app.setFolderTab("orca", true);
    app.setFolderTab("orca", false);
    arrive.forEach((f) => f());
    await switched;
    expect(app.folderTabs.orca.answer).toBeUndefined();

    // Asked twice: the older answer does not replace the newer one.
    arrive = [];
    const first = app.askFolderTab("orca"), second = app.askFolderTab("orca");
    arrive[0]();
    await first;
    expect(app.folderTabs.orca).toMatchObject({ waiting: true });
    arrive[1]();
    await second;
    expect(app.folderTabs.orca).toMatchObject({ waiting: false, answer: { setUp: true } });
    expect(states()).toEqual([["state", "--json"]]);
  });
});

describe("what a tab shows", () => {
  it("follows the switch and the last answer", () => {
    expect(shownTab(undefined, false).kind).toBe("checking");
    expect(shownTab(undefined, true).kind).toBe("checking");
    expect(shownTab({ tool: "orca", setUp: false }, false).kind).toBe("setUpFirst");
    expect(shownTab({ tool: "orca", setUp: false }, true).kind).toBe("setUpFirst");
    expect(shownTab({ tool: "orca", setUp: true }, false).kind).toBe("off");
    expect(shownTab({ tool: "orca", setUp: true }, true).kind).toBe("loading");
    expect(shownTab(listed, true).kind).toBe("rows");
    expect(shownTab(listed, false).kind).toBe("off");
  });
  it("takes a program that failed as not set up, with why", () => {
    expect(tabAnswer("herdr", { stdout: "", stderr: "error: no such option\n" })).toEqual({ tool: "herdr", setUp: false, reason: "no such option" });
    expect(tabAnswer("herdr", { stdout: "null", stderr: "" }).setUp).toBe(false);
  });
  it("starts a long list with the first few, under their headings", () => {
    const rows = (n: number) => Array.from({ length: n }, (_, i) => ({ name: String(i) }));
    const groups = [{ rows: rows(5) }, { title: "On a", rows: rows(5) }, { title: "On b", rows: rows(2) }];
    expect(countRows(groups)).toBe(12);
    expect(firstRows(groups, 8).map((g) => g.rows.length)).toEqual([5, 3]);
  });
  it("offers the ops bot no tier, and says why", () => {
    const r: RunsOn = { setting: "haiku", viaMainRepository: false, gateway: false, summary: "Claude Haiku (set here)" };
    const choices = [{ id: "haiku", title: "Claude Haiku" }, { id: "tier:quick", title: "Quick tier", warning: "w" }];
    expect(offeredModels(choices, r).length).toBe(2);
    expect(offeredModels(choices, { ...r, opsBot: true }).map((c) => c.id)).toEqual(["haiku"]);
    expect(modelHelp({ ...r, opsBot: true })).toContain("only Spillover's tools");
  });
});
