// The Delegates screen's "Claude accounts" list: one line per signed-in account.
import type { DelegateClaudeAccount } from "./types";

export const CAP_CHOICES = [50, 60, 70, 80, 90];

/** Under the name: whether a run could go there now, or why not, and its runs this week. */
export function accountLine(a: DelegateClaudeAccount): string {
  const used = a.used === undefined ? "Limit not known" : `${Math.round(a.used)}% used`;
  const runs = a.runs7Days === 0 ? "no runs this week" : `${a.runs7Days} run${a.runs7Days === 1 ? "" : "s"} this week`;
  const failed = a.failures7Days > 0 ? ` (${a.failures7Days} failed)` : "";
  if (!a.on) return `Off · ${used} · ${runs}${failed}`;
  return `${a.available ? "Available" : a.why} · ${runs}${failed}`;
}

/** The account the next run goes to: of the available ones, the one with the most limit left. */
export function nextAccount(list: DelegateClaudeAccount[]): DelegateClaudeAccount | undefined {
  return list
    .filter((a) => a.on && a.available && a.used !== undefined)
    .sort((a, b) => (a.used ?? 100) - (b.used ?? 100) || a.name.localeCompare(b.name))[0];
}

/** One sentence over the list. */
export function accountsSummary(list: DelegateClaudeAccount[], paused: boolean): string {
  if (paused) return "Delegating is paused: no run goes anywhere until it is resumed.";
  if (!list.some((a) => a.on)) return "No account is switched on, so delegated runs go to the providers.";
  const next = nextAccount(list);
  return next
    ? `The next delegated run goes to ${next.name}.`
    : "No switched-on account is under its cap with a known limit, so runs go to the providers.";
}
