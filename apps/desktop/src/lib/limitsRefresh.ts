import type { LimitsRefreshState } from "./types";

/** How often limits are refreshed (the CLI's LimitsRefresh.cadence): every sixth 30-second tick. */
export const CADENCE_MS = 180_000;

/** True when something other than this app (the background refresher, a command) refreshed
 *  limits within the cadence, so this app's scheduled check would ask Claude a second time. */
export function refreshedElsewhere(last: LimitsRefreshState | undefined, now: number): boolean {
  if (!last || last.by === "app") return false;
  const at = Date.parse(last.at);
  if (Number.isNaN(at)) return false;
  const age = now - at;
  return age >= 0 && age < CADENCE_MS;
}

const BY: Record<string, string> = {
  app: "this app",
  "mac-app": "the Mac app",
  background: "the background refresher",
  command: "spillover usage --refresh",
};

const PROBLEM: Record<string, string> = {
  "signed-out": "signed out",
  "rate-limited": "rate limited",
  "no-reading": "no limits reported",
  "no-claude": "Claude CLI not found",
  failed: "check failed",
};

/** "Limits refreshed 2m ago by the background refresher. Signed out: Work." */
export function refreshSentence(
  last: LimitsRefreshState | undefined,
  names: Record<string, string>,
  relative: (d: Date) => string,
): string {
  if (!last) return "Limits have not been refreshed on this computer yet.";
  let text = `Limits refreshed ${relative(new Date(last.at))} by ${BY[last.by] ?? last.by}.`;
  const byProblem: Record<string, string[]> = {};
  for (const [id, problem] of Object.entries(last.problems ?? {})) {
    (byProblem[problem] ??= []).push(names[id] ?? id);
  }
  for (const problem of Object.keys(byProblem).sort()) {
    const label = PROBLEM[problem] ?? problem;
    text += ` ${label[0].toUpperCase()}${label.slice(1)}: ${byProblem[problem].sort().join(", ")}.`;
  }
  return text;
}
