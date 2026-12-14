import type { OrcaStatus } from "./types";

/** Exit codes of `spillover orca on|off` when it refused and changed nothing. */
export const ORCA_EXIT_BUSY = 3;
export const ORCA_EXIT_REFUSED = 4;

export type OrcaChangeResult =
  | { kind: "done"; report: OrcaStatus }
  /** Orca agents are working or waiting for an answer: ask, then run again with --force. */
  | { kind: "needsForce"; message: string }
  /** Refused for another reason (Orca's database in use, another Orca running, another change
   *  running): nothing changed. */
  | { kind: "refused"; message: string }
  | { kind: "failed"; message: string };

/** What a run of `spillover orca on|off --json` came to, from its exit code and report. A
 *  refusal exits 3 or 4 with a report on stdout; it is never treated as a crash. */
export function orcaChangeResult(out: { ok: boolean; code: number; stdout: string; stderr: string }): OrcaChangeResult {
  if (out.ok || out.code === ORCA_EXIT_BUSY || out.code === ORCA_EXIT_REFUSED) {
    let report: OrcaStatus | undefined;
    try { report = JSON.parse(out.stdout) as OrcaStatus; } catch { report = undefined; }
    if (report) {
      if (out.code === ORCA_EXIT_BUSY || report.outcome === "busy") return { kind: "needsForce", message: report.message };
      if (out.code === ORCA_EXIT_REFUSED || report.outcome === "refused") return { kind: "refused", message: report.message };
      if (out.ok) return { kind: "done", report };
    }
  }
  const text = (out.stderr || out.stdout).trim().replace(/^error:\s*/, "");
  return { kind: "failed", message: text || `spillover exited with ${out.code}` };
}
