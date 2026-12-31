import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { single } from "./single";

const calls: string[][] = [];
const emitted: [string, unknown][] = [];
const open = { main: false, popover: false };
/** Answers of the program that are held back, by command. */
let hold: ((args: string[]) => Promise<void> | undefined) | undefined;
let generatedAt = "2026-12-31T00:00:00Z";

const state = () => ({
  schema: 1, generatedAt, home: "/Users/example", accounts: [{ id: "work", name: "Work" }], folders: [], sessions: [],
  setup: { editors: [], limitsRefresh: { at: new Date().toISOString(), by: "background", problems: {} } }, policy: {}, loginChanges: [],
});

vi.mock("@tauri-apps/api/core", () => ({
  invoke: async (command: string, { args }: { args: string[] } = { args: [] }) => {
    if (command !== "run_cli") return command === "launch_options" ? { platform: "linux" } : undefined;
    calls.push(args);
    await hold?.(args);
    const answer = args[0] === "state" ? state() : args[0] === "chats" ? { due: [], stoppedChats: [] } : [];
    return { ok: true, code: 0, stdout: JSON.stringify(answer), stderr: "" };
  },
}));
vi.mock("@tauri-apps/api/event", () => ({
  emit: async (event: string, payload: unknown) => { emitted.push([event, payload]); },
  listen: async () => () => {},
}));
vi.mock("@tauri-apps/api/window", () => ({
  Window: { getByLabel: async (label: "main" | "popover") => ({ isVisible: async () => open[label] }) },
}));

const settle = () => vi.advanceTimersByTimeAsync(100);
const count = (...words: string[]) => calls.filter((c) => words.every((w, i) => c[i] === w)).length;

async function started(view: "main" | "popover") {
  vi.resetModules();
  const { app } = await import("./app.svelte");
  app.start(view);
  await settle();
  calls.length = 0;
  emitted.length = 0;
  return app;
}

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubGlobal("localStorage", { getItem: () => null, setItem: () => {} });
  Object.assign(open, { main: false, popover: false });
  hold = undefined;
  calls.length = 0;
});
afterEach(() => { vi.useRealTimers(); vi.unstubAllGlobals(); });

describe("single", () => {
  it("never runs twice at once, and answers a change with a run that starts after it", async () => {
    let running = 0, most = 0, runs = 0;
    const s = single(async () => {
      runs += 1; running += 1; most = Math.max(most, running);
      await new Promise((r) => setTimeout(r, 50));
      running -= 1;
    });
    const all = [s.join(), s.join(), s.fresh(), s.fresh(), s.join()];
    await vi.advanceTimersByTimeAsync(200);
    await Promise.all(all);
    expect([runs, most]).toEqual([2, 1]);
  });

  it("goes on after a run that failed", async () => {
    let runs = 0;
    const s = single(async () => { runs += 1; if (runs === 1) throw new Error("no"); });
    const first = s.join().catch(() => "failed");
    const second = s.fresh();
    expect(await first).toBe("failed");
    await second;
    expect(runs).toBe(2);
  });
});

describe("the closed panel", () => {
  it("runs nothing, at start or later", async () => {
    vi.resetModules();
    const { app } = await import("./app.svelte");
    calls.length = 0;
    app.start("popover");
    await vi.advanceTimersByTimeAsync(20 * 60_000);
    expect(calls).toEqual([]);
    app.stop();
  });
});

describe("the main window", () => {
  it("keeps asking every 30 seconds while hidden, but not for token totals", async () => {
    const app = await started("main");
    await vi.advanceTimersByTimeAsync(20 * 60_000);
    expect(count("state")).toBe(40);
    expect(count("chats", "check")).toBe(40);
    expect(count("usage", "--json")).toBe(0);
    app.stop();
  });

  it("counts tokens when it is opened, and then every ten minutes", async () => {
    const app = await started("main");
    open.main = true;
    await app.mainOpened();
    await settle();
    expect(count("usage", "--json")).toBe(1);
    await vi.advanceTimersByTimeAsync(20 * 60_000);
    expect(count("usage", "--json")).toBe(3);
    app.stop();
  });

  it("starts no second state while one is running, however slow", async () => {
    const app = await started("main");
    let most = 0, now = 0;
    hold = async (args) => {
      if (args[0] !== "state") return;
      now += 1; most = Math.max(most, now);
      await new Promise((r) => setTimeout(r, 95_000));
      now -= 1;
    };
    await vi.advanceTimersByTimeAsync(10 * 60_000);
    expect(most).toBe(1);
    expect(count("state")).toBeGreaterThan(4);
    app.stop();
  });

  it("asks again after a change made while a state was running", async () => {
    const app = await started("main");
    let release = () => {};
    hold = (args) => args[0] === "state" && count("state") === 1 ? new Promise<void>((r) => { release = r; }) : undefined;
    void app.refreshState();
    const changed = app.assign("/work/shop", "work");
    await settle();
    expect(calls.map((c) => c[0])).toEqual(["state", "route"]);
    release();
    await changed;
    expect(calls.map((c) => c[0])).toEqual(["state", "route", "state"]);
    app.stop();
  });

  it("answers the opened panel at once, then with a new state", async () => {
    const app = await started("main");
    open.popover = true;
    const answered = app.panelOpened();
    expect(emitted.filter(([e]) => e === "spillover://share")).toHaveLength(1);
    await settle();
    await answered;
    // One new state for the panel, and one after the account's limits were checked.
    expect([count("state"), count("usage", "--refresh")]).toEqual([2, 1]);
    expect(emitted.filter(([e]) => e === "spillover://share")).toHaveLength(3);
    app.stop();
  });
});
