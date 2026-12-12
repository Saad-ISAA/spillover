// Pure helpers behind the charts: day keys, stacking, the fixed model order with its "Other"
// fold, and the change against an earlier period. No colours and no DOM here.

import type { DelegateUsageRow } from "./types";

/** Categorical slots for delegated models (dataviz reference palette, validated for both modes). */
export const MODEL_SLOTS = 8;
/** The key the 9th and later models fold into. */
export const OTHER = "__other__";

/** A local date as yyyy-MM-dd. */
export function dayKey(d: Date): string {
  const p = (n: number) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
}

/** The `n` local days ending with `end`'s day, oldest first. */
export function lastDays(end: Date, n: number): string[] {
  const out: string[] = [];
  for (let i = n - 1; i >= 0; i--) out.push(dayKey(new Date(end.getFullYear(), end.getMonth(), end.getDate() - i)));
  return out;
}

export const rowTokens = (r: DelegateUsageRow) => r.inputTokens + r.outputTokens;

/** Every model in the rows, by all-time tokens (most first), then by name. This order gives each
 *  model its colour slot, so it is computed from all rows, never from a filtered range. */
export function modelOrder(rows: DelegateUsageRow[]): string[] {
  const totals = new Map<string, number>();
  for (const r of rows) totals.set(r.model, (totals.get(r.model) ?? 0) + rowTokens(r));
  return [...totals.entries()].sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0)).map(([m]) => m);
}

/** The series key a model is drawn as: itself in the first `MODEL_SLOTS` places, else Other. */
export function modelKey(order: string[], model: string): string {
  const i = order.indexOf(model);
  return i >= 0 && i < MODEL_SLOTS ? model : OTHER;
}

/** The colour slot of a series key (0-7), or -1 for Other. */
export function modelSlot(order: string[], key: string): number {
  if (key === OTHER) return -1;
  const i = order.indexOf(key);
  return i >= 0 && i < MODEL_SLOTS ? i : -1;
}

/** The series keys that appear in `rows`, in slot order, with Other last when anything folds. */
export function seriesKeys(order: string[], rows: DelegateUsageRow[]): string[] {
  const present = new Set(rows.map((r) => modelKey(order, r.model)));
  const keys = order.slice(0, MODEL_SLOTS).filter((m) => present.has(m));
  if (present.has(OTHER)) keys.push(OTHER);
  return keys;
}

/** Day by series values for a stacked chart: matrix[day][series]. */
export function delegateMatrix(rows: DelegateUsageRow[], days: string[], keys: string[], order: string[], value: (r: DelegateUsageRow) => number = rowTokens): number[][] {
  const dayIndex = new Map(days.map((d, i) => [d, i]));
  const keyIndex = new Map(keys.map((k, i) => [k, i]));
  const m = days.map(() => keys.map(() => 0));
  for (const r of rows) {
    const di = dayIndex.get(r.day);
    const ki = keyIndex.get(modelKey(order, r.model));
    if (di === undefined || ki === undefined) continue;
    m[di][ki] += value(r);
  }
  return m;
}

/** Bottom and top of each segment in one stacked column (series order, bottom first). */
export function stackColumn(values: number[]): [number, number][] {
  let base = 0;
  return values.map((v) => {
    const y0 = base;
    base += Math.max(0, v);
    return [y0, base];
  });
}

/** Totals by name across several lists, largest first (then by name). */
export function mergeNamed(lists: { name: string; tokens: number }[][]): { name: string; tokens: number }[] {
  const m = new Map<string, number>();
  for (const l of lists) for (const x of l) m.set(x.name, (m.get(x.name) ?? 0) + x.tokens);
  return [...m.entries()].map(([name, tokens]) => ({ name, tokens })).sort((a, b) => b.tokens - a.tokens || a.name.localeCompare(b.name));
}

/** The sum of the last `n` values, and of the `n` before them when the series reaches back that far. */
export function periods(values: number[], n: number): { current: number; previous?: number } {
  const sum = (a: number[]) => a.reduce((s, v) => s + v, 0);
  const current = sum(values.slice(-n));
  if (values.length < 2 * n) return { current };
  return { current, previous: sum(values.slice(-2 * n, -n)) };
}

/** Change as a fraction (0.18 is +18%); none when there is nothing to compare with. */
export function change(current: number, previous: number | undefined): number | undefined {
  if (previous === undefined || previous <= 0) return undefined;
  return (current - previous) / previous;
}

/** "+18%", "−4%", "0%". */
export function changeText(c: number): string {
  const pct = Math.round(Math.abs(c) * 100);
  if (pct === 0) return "0%";
  return `${c > 0 ? "+" : "−"}${pct}%`;
}

/** The CSS colour of a delegated-model series key. */
export function modelColor(order: string[], key: string): string {
  const slot = modelSlot(order, key);
  return slot < 0 ? "var(--m-other)" : `var(--m${slot})`;
}

export const modelLabel = (key: string) => (key === OTHER ? "Other" : key);
