import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { single } from "./single";

const calls: string[][] = [];
const emitted: [string, unknown][] = [];
const open = { main: false, popover: false };
const listeners: Record<string, (e: { payload: unknown }) => void> = {};
/** The time limit each command was given, by its first two words. */
const limits: Record<string, number | null> = {};
/** Commands that never answer and are stopped once their limit is over, as the shell does. */
let hangs: ((args: string[]) => boolean) | undefined;
let due: { conversationId: string }[] = [];
const accounts = [{ id: "work", name: "Work" }];
let providers: object[] = [];
/** When another program last checked the limits: now, unless a test says otherwise. */
let refreshedAt: string | undefined;
/** Answers of the program that are held back, by command. */
let hold: ((args: string[]) => Promise<void> | undefined) | undefined;
let generatedAt = "2026-12-31T00:00:00Z";

const state = () => ({
  schema: 1, generatedAt, home: "/Users/example", accounts, folders: [], sessions: [],
  setup: { editors: [], limitsRefresh: { at: refreshedAt ?? new Date().toISOString(), by: "background", problems: {} } }, policy: { resumeChats: true }, loginChanges: [], delegate: { providers },
});

vi.mock("@tauri-apps/api/core", () => ({
  invoke: async (command: string, { args, limitSeconds }: { args: string[]; limitSeconds?: number | null } = { args: [] }) => {
    if (command !== "run_cli") return command === "launch_options" ? { platform: "linux" } : undefined;
    calls.push(args);
    limits[args.slice(0, 2).join(" ")] = limitSeconds ?? null;
    if (hangs?.(args)) {
      if (!limitSeconds) return new Promise(() => {});
      await new Promise((r) => setTimeout(r, limitSeconds * 1000));
      return { ok: false, code: -1, stdout: "", stderr: "No answer.", timedOut: true };
    }
    await hold?.(args);
    const answer = args[0] === "state" ? state() : args[0] === "chats" ? args[1] === "check" ? { due, stoppedChats: [] } : { outcome: "resumed" } : [];
    return { ok: true, code: 0, stdout: JSON.stringify(answer), stderr: "" };
  },
}));
vi.mock("@tauri-apps/api/event", () => ({
  emit: async (event: string, payload: unknown) => { emitted.push([event, payload]); },
  listen: async (event: string, heard: (e: { payload: unknown }) => void) => { listeners[event] = heard; return () => {}; },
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
  hold = hangs = undefined;
  due = [];
  providers = [];
  accounts.length = 1;
  refreshedAt = undefined;
  generatedAt = "2026-12-31T00:00:00Z";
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
    // Told of both, and of the chats that were looked at.
    expect(emitted.filter(([e]) => e === "spillover://share")).toHaveLength(4);
    app.stop();
  });
});

const share = (over: object = {}) => listeners["spillover://share"]({ payload: { state: state(), askedAgo: 0, problems: {}, logins: {}, dueChats: {}, ...over } });

describe("a repeated command that never answers", () => {
  const kinds: [string, (a: string[]) => boolean][] = [
    ["state", (a) => a[0] === "state"],
    ["chats check", (a) => a[1] === "check"],
    ["usage --follow", (a) => a[1] === "--follow"],
    ["usage --refresh", (a) => a[1] === "--refresh"],
    ["profile logins", (a) => a[1] === "logins"],
  ];
  it.each(kinds)("does not stop later rounds: %s", async (_, stuck) => {
    const app = await started("main");
    hangs = stuck;
    refreshedAt = "2020-01-01T00:00:00Z";
    await vi.advanceTimersByTimeAsync(30 * 60_000);
    expect(app.trouble).toContain("No answer.");
    const asked = calls.filter(stuck).length;
    expect(asked).toBeGreaterThan(1);
    // What was known stays, and the note goes with the next answer.
    expect(app.state).toBeDefined();
    hangs = undefined;
    await vi.advanceTimersByTimeAsync(30 * 60_000);
    expect(calls.filter(stuck).length).toBeGreaterThan(asked + 2);
    expect(app.trouble).toBeUndefined();
    app.stop();
  });

  it("is still told when it is one account's limits and the others answer", async () => {
    accounts.push({ id: "home", name: "Home" });
    const app = await started("main");
    refreshedAt = "2020-01-01T00:00:00Z";
    hangs = (a) => a[1] === "--refresh" && a[3] === "work";
    await vi.advanceTimersByTimeAsync(9 * 60_000);
    expect(count("usage", "--refresh", "--profile", "home")).toBeGreaterThan(0);
    expect(app.trouble).toContain("Checking limits");
    app.stop();
  });

  it("counts tokens again after a count that never ended", async () => {
    const app = await started("main");
    open.main = true;
    hangs = (a) => a[0] === "usage" && a[1] === "--json";
    await vi.advanceTimersByTimeAsync(3 * 3600_000);
    expect(count("usage", "--json")).toBeGreaterThan(1);
    app.stop();
  });

  it("is only cut off when it is a question", async () => {
    const app = await started("main");
    await app.assign("/work/shop", "work");
    await app.delegate(["run"]);
    await app.mcp(["install"]);
    expect([limits["route set"] ?? null, limits["delegate run"], limits["mcp install"]]).toEqual([null, null, null]);
    expect(limits["state --json"]).toBeGreaterThanOrEqual(300);
    app.stop();
  });

  it("lets the other due chats go on while one resume hangs, and never starts that one twice", async () => {
    const app = await started("main");
    // Resuming by itself needs a place to do it.
    Object.defineProperty(app, "resumeHosts", { value: { resumeChats: true, herdrOn: true, orcaOn: true } });
    due = [{ conversationId: "a" }, { conversationId: "b" }];
    hangs = (a) => a[1] === "resume" && a[2] === "a";
    await vi.advanceTimersByTimeAsync(20 * 60_000);
    expect(count("chats", "resume", "a")).toBe(1);
    expect(limits["chats resume"]).toBeNull();
    expect(count("chats", "resume", "b")).toBeGreaterThan(1);
    expect(app.trouble).toContain("Resuming a chat");
    app.stop();
  });
});

describe("the open panel", () => {
  it("asks for itself once the main window is not heard any more, and only then", async () => {
    const app = await started("popover");
    open.popover = true;
    share();
    // The main window goes on telling what it knows, however slow its next answer is.
    for (let i = 0; i < 10; i++) { await vi.advanceTimersByTimeAsync(30_000); share({ askedAgo: 30_000 * (i + 1) }); }
    expect(calls).toEqual([]);
    await vi.advanceTimersByTimeAsync(5 * 60_000);
    expect(count("state")).toBeGreaterThanOrEqual(6);
    expect(count("chats", "check")).toBeGreaterThanOrEqual(6);
    open.popover = false;
    calls.length = 0;
    await vi.advanceTimersByTimeAsync(5 * 60_000);
    expect(calls).toEqual([]);
    app.stop();
  });

  it("asks for itself soon after it is opened again without an answer", async () => {
    const app = await started("popover");
    share();
    await vi.advanceTimersByTimeAsync(10 * 60_000);
    open.popover = true;
    void app.panelOpened();
    await vi.advanceTimersByTimeAsync(2000);
    expect(count("state")).toBe(1);
    app.stop();
  });

  it("takes a newer state also after the clock was set back, and never an older one", async () => {
    const app = await started("popover");
    share();
    await vi.advanceTimersByTimeAsync(1000);
    generatedAt = "2026-12-30T00:00:00Z";
    share();
    expect(app.state?.generatedAt).toBe(generatedAt);
    generatedAt = "2026-12-31T09:00:00Z";
    share({ askedAgo: 5000 });
    expect(app.state?.generatedAt).toBe("2026-12-30T00:00:00Z");
    app.stop();
  });

  it("hears every 30 seconds from the main window while its answers are slow", async () => {
    const app = await started("main");
    open.popover = true;
    hangs = (a) => a[0] === "state" || a[0] === "chats";
    await vi.advanceTimersByTimeAsync(4 * 60_000);
    expect(emitted.filter(([e]) => e === "spillover://share").length).toBeGreaterThanOrEqual(8);
    app.stop();
  });

  it("is told at once about a chat that can continue", async () => {
    const app = await started("main");
    open.popover = true;
    due = [{ conversationId: "a" }];
    await app.checkStoppedChats();
    const last = emitted.filter(([e]) => e === "spillover://share").at(-1)?.[1] as { dueChats: object } | undefined;
    expect(last?.dueChats).toEqual({ a: true });
    app.stop();
  });
});

describe("usage", () => {
  it("shows what was delegated also when it is opened before the first state", async () => {
    vi.resetModules();
    providers = [{ id: "example" }];
    hold = (a) => a[0] === "state" ? new Promise((r) => setTimeout(r, 5000)) : undefined;
    const { app } = await import("./app.svelte");
    app.start("main");
    void app.scanUsage();
    await vi.advanceTimersByTimeAsync(6000);
    expect(count("delegate", "usage")).toBe(1);
    app.stop();
  });

  it("is counted again after the clock was set back", async () => {
    const app = await started("main");
    open.main = true;
    await app.mainOpened();
    await settle();
    vi.setSystemTime(Date.now() - 24 * 3600_000);
    await vi.advanceTimersByTimeAsync(60_000);
    expect(count("usage", "--json")).toBe(2);
    app.stop();
  });
});
