// Text formatting shared by every screen, mirrored from the macOS app (Fmt and Outlook in
// Theme.swift). Presentation only: every number and decision comes from the `spillover` JSON.

import type { Account, Forecast, Tone, UsageWindow, WindowKind } from "./types";

export const WARNING_THRESHOLD = 80;

export const fmt = {
  home: "",

  /** "A", "A and B", "A, B and C". */
  list(items: string[]): string {
    if (items.length <= 1) return items[0] ?? "";
    return items.slice(0, -1).join(", ") + " and " + items[items.length - 1];
  },

  shortFolder(path: string): string {
    const home = fmt.home;
    if (!home) return path;
    if (path === home) return "~";
    if (path.startsWith(home + "/")) return "~" + path.slice(home.length);
    return path;
  },

  folderName(path: string): string {
    const trimmed = path.replace(/\/+$/, "");
    return trimmed.slice(trimmed.lastIndexOf("/") + 1) || "/";
  },

  parentFolder(path: string): string {
    const trimmed = path.replace(/\/+$/, "");
    const i = trimmed.lastIndexOf("/");
    return fmt.shortFolder(i <= 0 ? "/" : trimmed.slice(0, i));
  },

  /** "just now", "5m ago", "in 2h". */
  relative(date: Date, now: Date = new Date()): string {
    const s = (date.getTime() - now.getTime()) / 1000;
    if (Math.abs(s) < 45) return "just now";
    const a = Math.abs(s);
    let text: string;
    if (a < 3600) text = `${Math.round(a / 60)}m`;
    else if (a < 86400) text = `${Math.round(a / 3600)}h`;
    else if (a < 86400 * 7) text = `${Math.round(a / 86400)}d`;
    else text = `${Math.round(a / (86400 * 7))}w`;
    return s < 0 ? `${text} ago` : `in ${text}`;
  },

  /** "2h 14m", "3d 4h", "12m". */
  duration(seconds: number): string {
    const s = Math.max(0, Math.floor(seconds));
    const d = Math.floor(s / 86400);
    const h = Math.floor((s % 86400) / 3600);
    const m = Math.floor((s % 3600) / 60);
    if (d > 0) return h > 0 ? `${d}d ${h}h` : `${d}d`;
    if (h > 0) return `${h}h ${m}m`;
    return `${Math.max(m, 1)}m`;
  },

  countdown(to: Date, now: Date = new Date()): string {
    return to <= now ? "now" : fmt.duration((to.getTime() - now.getTime()) / 1000);
  },

  /** Time to a window's reset, or a dash when nothing is used yet. */
  reset(w: UsageWindow | undefined, now: Date, missing = "no reading"): { value: string; caption: string } {
    if (!w) return { value: "–", caption: missing };
    if (w.used <= 0) return { value: "–", caption: "not started" };
    return { value: fmt.countdown(new Date(w.resetsAt), now), caption: "to reset" };
  },

  /** "14:05" today, "Thu 14:05" this week, "12 Nov" later (in the locale's clock). */
  moment(date: Date, now: Date = new Date()): string {
    const sameDay = date.toDateString() === now.toDateString();
    const time = new Intl.DateTimeFormat(undefined, { hour: "numeric", minute: "2-digit" }).format(date);
    if (sameDay) return time;
    if (Math.abs(date.getTime() - now.getTime()) < 6 * 86400 * 1000) {
      return new Intl.DateTimeFormat(undefined, { weekday: "short" }).format(date) + " " + time;
    }
    return new Intl.DateTimeFormat(undefined, { day: "numeric", month: "short" }).format(date);
  },

  percent(v: number): string {
    return `${Math.round(v)}%`;
  },

  tokens(n: number): string {
    if (n >= 1e9) return (n / 1e9).toFixed(1) + "B";
    if (n >= 1e6) return (n / 1e6).toFixed(1) + "M";
    if (n >= 1e3) return (n / 1e3).toFixed(1) + "K";
    return `${n}`;
  },

  plural(n: number, word: string): string {
    return `${n} ${word}${n === 1 ? "" : "s"}`;
  },

  dayInitial(isoDay: string): string {
    return new Intl.DateTimeFormat(undefined, { weekday: "narrow" }).format(localDay(isoDay));
  },
};

/** A yyyy-MM-dd key as local midnight. */
export function localDay(isoDay: string): Date {
  const [y, m, d] = isoDay.split("-").map(Number);
  return new Date(y, m - 1, d);
}

/** Gauge colour by how full a limit is: data hue while fine, amber from 80%, red from 95%. */
export function loadTone(percent: number): Tone {
  if (percent < WARNING_THRESHOLD) return "data";
  if (percent < 95) return "warning";
  return "negative";
}

export function toneVar(t: Tone): string {
  return t === "neutral" ? "var(--muted)" : `var(--${t})`;
}

export function washVar(t: Tone): string {
  switch (t) {
    case "positive": return "var(--positive-wash)";
    case "warning": return "var(--warning-wash)";
    case "negative": return "var(--negative-wash)";
    default: return "var(--raised)";
  }
}

export function windowOf(a: Account | undefined, kind: WindowKind): UsageWindow | undefined {
  return a?.usage?.windows.find((w) => w.kind === kind);
}

/** Plain-language reading of a forecast, with the tone it should carry. */
export function outlookSentence(f: Forecast, kind: WindowKind, now: Date): { text: string; tone: Tone } {
  const window = kind === "five_hour" ? "session limit" : "weekly limit";
  switch (f.outlook) {
    case "full":
      return { text: `The ${window} is used up until ${fmt.moment(new Date(f.resetsAt), now)}.`, tone: "negative" };
    case "runsOut": {
      const early = f.early ?? 0;
      const tone: Tone = early > (kind === "five_hour" ? 1800 : 6 * 3600) ? "negative" : "warning";
      return {
        text: `At this pace the ${window} runs out ${fmt.moment(new Date(f.runsOutAt!), now)}, ${fmt.duration(early)} before it resets.`,
        tone,
      };
    }
    case "lastsUntilReset":
      return { text: `At this pace about ${fmt.percent(f.projected ?? 0)} of the ${window} is used by the reset.`, tone: "neutral" };
    case "idle":
      return { text: `Nothing used in this ${kind === "five_hour" ? "session" : "week"} yet.`, tone: "neutral" };
    case "tooEarly":
      return { text: `Too early in this ${kind === "five_hour" ? "session" : "week"} to forecast.`, tone: "neutral" };
  }
}

/** The finding in two or three words, for an account's card. */
export function outlookTag(f: Forecast, kind: WindowKind, now: Date): { text: string; tone: Tone } | undefined {
  if (f.outlook === "full") return { text: "Limit reached", tone: "negative" };
  if (f.outlook === "runsOut") {
    const at = new Date(f.runsOutAt!);
    const sameDay = at.toDateString() === now.toDateString();
    const when = sameDay
      ? new Intl.DateTimeFormat(undefined, { hour: "numeric" }).format(at)
      : new Intl.DateTimeFormat(undefined, { weekday: "short" }).format(at);
    return { text: `Runs out ${when}`, tone: outlookSentence(f, kind, now).tone };
  }
  return undefined;
}

/** An account's most urgent window, when a limit is used up or heading there before it resets. */
export function urgent(a: Account | undefined): { window: UsageWindow; forecast: Forecast } | undefined {
  let best: { window: UsageWindow; forecast: Forecast } | undefined;
  for (const w of a?.usage?.windows ?? []) {
    if (w.kind === "spend_limit" || !w.forecast || w.forecast.urgency <= 0) continue;
    if (!best || w.forecast.urgency > best.forecast.urgency) best = { window: w, forecast: w.forecast };
  }
  return best;
}

/** Each account keeps one identity hue everywhere; Default is slate. Hues follow display order. */
export function identityIndex(accounts: Account[], id: string): number {
  const a = accounts.find((x) => x.id === id);
  if (!a || a.isDefault) return 6;
  const order = accounts.filter((x) => !x.isDefault).map((x) => x.id);
  const i = order.indexOf(id);
  if (i >= 0) return i % 6;
  let sum = 0;
  for (const ch of id) sum += ch.codePointAt(0) ?? 0;
  return sum % 6;
}
