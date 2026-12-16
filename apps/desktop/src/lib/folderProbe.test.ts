import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { FolderProbe } from "./folderProbe.svelte";
import type { Resolution, RunsOn } from "./types";

const account = (profileId: string): Resolution => ({ resolution: { kind: "routed", profileId } }) as unknown as Resolution;
const model = (summary: string): RunsOn => ({ setting: "usual", viaMainRepository: false, gateway: false, summary });

/** Answers are given by hand, in any order. */
function fake() {
  const which: { path: string; answer: (id: string) => Promise<void> }[] = [];
  const runsOn: { path: string; answer: (s: string) => Promise<void> }[] = [];
  const probe = new FolderProbe({
    which: (path) => new Promise((ok) => which.push({ path, answer: async (id) => { ok(account(id)); await Promise.resolve(); } })),
    runsOn: (path) => new Promise((ok) => runsOn.push({ path, answer: async (s) => { ok(model(s)); await Promise.resolve(); } })),
  });
  return { probe, which, runsOn };
}

describe("which account will Claude use here", () => {
  beforeEach(() => { vi.useFakeTimers(); });
  afterEach(() => { vi.useRealTimers(); });

  it("reads both again when the state is refreshed, showing the old text until then", async () => {
    const { probe, which, runsOn } = fake();
    probe.follow("/a");
    vi.advanceTimersByTime(200);
    await which[0].answer("work");
    await runsOn[0].answer("Quick tier");

    probe.follow("/a");
    expect([which.length, runsOn.length]).toEqual([2, 2]);
    expect(probe.resolution).toEqual(account("work"));
    expect(probe.runsOn?.summary).toBe("Quick tier");
    await which[1].answer("home");
    await runsOn[1].answer("Delegating is paused");
    expect(probe.resolution).toEqual(account("home"));
    expect(probe.runsOn?.summary).toBe("Delegating is paused");
  });

  it("asks nothing while the field is empty", () => {
    const { probe, which, runsOn } = fake();
    probe.follow("");
    probe.follow("");
    vi.advanceTimersByTime(1000);
    expect([which.length, runsOn.length]).toEqual([0, 0]);
  });

  it("waits until typing stops", () => {
    const { probe, which } = fake();
    probe.follow("/a")?.();
    probe.follow("/ab");
    vi.advanceTimersByTime(200);
    expect(which.map((q) => q.path)).toEqual(["/ab"]);
  });

  it("drops a late answer for an old path, an emptied field or an earlier read", async () => {
    const { probe, which, runsOn } = fake();
    probe.follow("/a");
    vi.advanceTimersByTime(200);
    probe.follow("/b");
    await which[0].answer("old");
    await runsOn[0].answer("old");
    expect([probe.resolution, probe.runsOn]).toEqual([undefined, undefined]);
    vi.advanceTimersByTime(200);

    probe.follow("/b");
    await which[2].answer("new");
    await which[1].answer("old");
    expect(probe.resolution).toEqual(account("new"));

    probe.follow("/b");
    probe.follow("");
    await which[3].answer("old");
    expect(probe.resolution).toBeUndefined();
  });
});
