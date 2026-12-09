import { describe, expect, it } from "vitest";
import { fmt, identityIndex, loadTone, outlookSentence, urgent } from "./fmt";
import { monotonePath, niceTicks } from "./chart";
import type { Account, Forecast, UsageWindow } from "./types";

const forecast = (over: Partial<Forecast>): Forecast => ({
  windowStart: "2026-12-01T00:00:00Z", resetsAt: "2026-12-08T00:00:00Z", used: 50, elapsedFraction: 0.5,
  paceDelta: 0, outlook: "lastsUntilReset", urgency: 0, ...over,
});

const account = (id: string, isDefault = false, windows: UsageWindow[] = []): Account =>
  ({ id, name: id, isDefault, folders: [], history: [], statusline: false, running: 0, sameLoginAs: [], autoUnavailable: false, organization: false, autoMovesAllowed: false,
     usage: windows.length ? { capturedAt: "2026-12-01T00:00:00Z", peak: 0, windows, outOfRoom: false } : undefined } as unknown as Account);

describe("fmt", () => {
  it("joins lists the way the macOS app does", () => {
    expect(fmt.list(["A"])).toBe("A");
    expect(fmt.list(["A", "B", "C"])).toBe("A, B and C");
  });
  it("shortens folders under home", () => {
    fmt.home = "/home/example";
    expect(fmt.shortFolder("/home/example/Code/api")).toBe("~/Code/api");
    expect(fmt.shortFolder("/home/examples")).toBe("/home/examples");
    expect(fmt.parentFolder("/home/example/Code/api")).toBe("~/Code");
    expect(fmt.folderName("/home/example/Code/api/")).toBe("api");
  });
  it("formats durations, tokens and relative times", () => {
    expect(fmt.duration(3 * 86400 + 4 * 3600)).toBe("3d 4h");
    expect(fmt.duration(2 * 3600 + 14 * 60)).toBe("2h 14m");
    expect(fmt.duration(5)).toBe("1m");
    expect(fmt.tokens(63_800_000)).toBe("63.8M");
    expect(fmt.tokens(950)).toBe("950");
    const now = new Date("2026-12-09T12:00:00Z");
    expect(fmt.relative(new Date("2026-12-09T11:55:00Z"), now)).toBe("5m ago");
    expect(fmt.relative(new Date("2026-12-09T11:59:50Z"), now)).toBe("just now");
    expect(fmt.plural(1, "chat")).toBe("1 chat");
    expect(fmt.plural(3, "chat")).toBe("3 chats");
  });
});

describe("tones and outlook", () => {
  it("colours load amber from 80% and red from 95%", () => {
    expect(loadTone(79)).toBe("data");
    expect(loadTone(80)).toBe("warning");
    expect(loadTone(95)).toBe("negative");
  });
  it("is negative when the week runs out more than six hours early", () => {
    const now = new Date("2026-12-05T00:00:00Z");
    const f = forecast({ outlook: "runsOut", runsOutAt: "2026-12-06T00:00:00Z", early: 2 * 86400 });
    expect(outlookSentence(f, "seven_day", now).tone).toBe("negative");
    expect(outlookSentence({ ...f, early: 3600 }, "seven_day", now).tone).toBe("warning");
  });
  it("picks the most urgent window", () => {
    const w = (kind: UsageWindow["kind"], urgency: number): UsageWindow =>
      ({ kind, used: 50, reported: 50, resetsAt: "2026-12-08T00:00:00Z", forecast: forecast({ urgency }), capReached: false } as UsageWindow);
    expect(urgent(account("a", false, [w("five_hour", 2.1), w("seven_day", 2.5)]))?.window.kind).toBe("seven_day");
    expect(urgent(account("a", false, [w("five_hour", 0)]))).toBeUndefined();
  });
  it("gives Default the slate hue and others hues in display order", () => {
    const list = [account("default", true), account("work"), account("personal")];
    expect(identityIndex(list, "default")).toBe(6);
    expect(identityIndex(list, "work")).toBe(0);
    expect(identityIndex(list, "personal")).toBe(1);
  });
});

describe("chart helpers", () => {
  it("never overshoots a flat step", () => {
    const d = monotonePath([{ x: 0, y: 10 }, { x: 10, y: 10 }, { x: 20, y: 0 }]);
    const ys = [...d.matchAll(/[ ,C](-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)/g)].map((m) => Number(m[2]));
    expect(Math.max(...ys)).toBeLessThanOrEqual(10);
    expect(Math.min(...ys)).toBeGreaterThanOrEqual(0);
  });
  it("rounds tick steps", () => {
    expect(niceTicks(7_600_000, 4)).toEqual([0, 2_000_000, 4_000_000, 6_000_000, 8_000_000]);
  });
});
