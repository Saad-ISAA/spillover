import { describe, expect, it } from "vitest";
import {
  OTHER, change, changeText, dayKey, delegateMatrix, lastDays, mergeNamed, modelKey, modelOrder, modelSlot, periods, seriesKeys, stackColumn,
} from "./series";
import { columnPath } from "./chart";
import type { DelegateUsageRow } from "./types";

const row = (day: string, model: string, inputTokens: number, outputTokens = 0, requests = 1, failures = 0): DelegateUsageRow =>
  ({ day, model, inputTokens, outputTokens, requests, failures });

describe("days", () => {
  it("keys local days and lists the last n, oldest first", () => {
    expect(dayKey(new Date(2026, 0, 5))).toBe("2026-01-05");
    expect(lastDays(new Date(2026, 2, 2, 15), 3)).toEqual(["2026-02-28", "2026-03-01", "2026-03-02"]);
  });
});

describe("model order", () => {
  it("sorts by all-time tokens, then by name", () => {
    const rows = [row("2026-01-01", "b", 10), row("2026-01-02", "a", 10), row("2026-01-01", "c", 5, 30), row("2026-01-03", "b", 1)];
    expect(modelOrder(rows)).toEqual(["c", "b", "a"]);
  });

  it("keeps a model's slot when a range leaves others out", () => {
    const all = [row("d1", "big", 100), row("d1", "mid", 50), row("d2", "small", 10)];
    const order = modelOrder(all);
    const recent = all.filter((r) => r.day === "d2");
    expect(seriesKeys(order, recent)).toEqual(["small"]);
    expect(modelSlot(order, "small")).toBe(2);
  });

  it("folds the 9th and later models into Other, listed last", () => {
    const rows = Array.from({ length: 10 }, (_, i) => row("d", `m${i}`, 100 - i));
    const order = modelOrder(rows);
    expect(modelKey(order, "m7")).toBe("m7");
    expect(modelKey(order, "m8")).toBe(OTHER);
    expect(modelKey(order, "unknown")).toBe(OTHER);
    expect(modelSlot(order, OTHER)).toBe(-1);
    const keys = seriesKeys(order, rows);
    expect(keys).toHaveLength(9);
    expect(keys[8]).toBe(OTHER);
  });

  it("builds a day by series matrix, summing folded models", () => {
    const rows = [...Array.from({ length: 10 }, (_, i) => row("d2", `m${i}`, 100 - i)), row("d1", "m0", 5, 5), row("x", "m0", 999)];
    const order = modelOrder(rows);
    const keys = seriesKeys(order, rows);
    const m = delegateMatrix(rows, ["d1", "d2"], keys, order);
    expect(m[0][0]).toBe(10);
    expect(m[1][0]).toBe(100);
    expect(m[1][8]).toBe(92 + 91);
    const requests = delegateMatrix(rows, ["d1", "d2"], keys, order, (r) => r.requests);
    expect(requests[1][8]).toBe(2);
  });
});

describe("stacking", () => {
  it("stacks segments bottom first and ignores negatives", () => {
    expect(stackColumn([3, 0, 2, -1])).toEqual([[0, 3], [3, 3], [3, 5], [5, 5]]);
  });
  it("draws a column with a rounded top and a square base", () => {
    expect(columnPath(0, 0, 10, 20)).toBe("M0,20V4Q0,0 4,0H6Q10,0 10,4V20Z");
    expect(columnPath(0, 0, 10, 0)).toBe("");
    expect(columnPath(0, 18, 10, 2)).toContain("V20Z");
  });
});

describe("merging and deltas", () => {
  it("merges named totals across accounts", () => {
    expect(mergeNamed([[{ name: "a", tokens: 1 }, { name: "b", tokens: 5 }], [{ name: "a", tokens: 6 }]]))
      .toEqual([{ name: "a", tokens: 7 }, { name: "b", tokens: 5 }]);
  });
  it("compares the last period with the one before when the data covers it", () => {
    expect(periods([1, 1, 1, 2, 2, 2], 3)).toEqual({ current: 6, previous: 3 });
    expect(periods([1, 2, 3], 3)).toEqual({ current: 6 });
  });
  it("gives a change only against a non-zero earlier period", () => {
    expect(change(118, 100)).toBeCloseTo(0.18);
    expect(change(5, 0)).toBeUndefined();
    expect(change(5, undefined)).toBeUndefined();
    expect(changeText(0.18)).toBe("+18%");
    expect(changeText(-0.042)).toBe("−4%");
    expect(changeText(0.001)).toBe("0%");
  });
});
