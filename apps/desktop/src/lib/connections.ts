import type { ConnectionMoveRecord, ConnectionReport, ConnectionSetting, ConnectionChat, ConnectionTool, Tone } from "./types";

/** Exit codes of `spillover connect move`. */
export const MOVE_EXIT_BUSY = 3;
export const MOVE_EXIT_REFUSED = 4;

/** The choices each tool takes, in the order Setup shows them. */
export const CONNECTION_FIELDS: Record<ConnectionTool, { key: string; label: string; placeholder: string }[]> = {
  herdr: [
    { key: "hc", label: "hc command", placeholder: "Found on PATH or in ~/.local/bin" },
    { key: "socket", label: "Core socket", placeholder: "Herdr's default" },
  ],
  orca: [
    { key: "data", label: "Data folder", placeholder: "Found by itself" },
    { key: "profile", label: "Profile", placeholder: "The one Orca opens" },
    { key: "cli", label: "Orca command", placeholder: "Found by itself" },
  ],
};

/** Arguments for `spillover connect`: only the fields the person changed are sent (an emptied
 *  field is sent empty, which goes back to finding it). With `check`, nothing is saved. */
export function connectArgs(tool: ConnectionTool, changed: Record<string, string> = {}, check = false): string[] {
  const args = ["connect", tool];
  if (check) return [...args, "--check", "--json"];
  for (const { key } of CONNECTION_FIELDS[tool]) {
    if (key in changed) args.push(`--${key}=${changed[key].trim()}`);
  }
  return [...args, "--json"];
}

/** What a run of `spillover connect herdr|orca --json` came to. An unreachable tool exits 1 with
 *  its report: that is a result to show, not a crash. */
export function connectResult(out: { ok: boolean; code: number; stdout: string; stderr: string }):
  | { kind: "report"; report: ConnectionReport }
  | { kind: "failed"; message: string } {
  if (out.ok || out.code === 1 || out.code === MOVE_EXIT_REFUSED) {
    try {
      const parsed = JSON.parse(out.stdout) as ConnectionReport | { error: string };
      if ("error" in parsed) return { kind: "failed", message: parsed.error };
      if (parsed && Array.isArray(parsed.spaces)) return { kind: "report", report: parsed };
    } catch { /* fall through */ }
  }
  const text = (out.stderr || out.stdout).trim().replace(/^error:\s*/, "");
  return { kind: "failed", message: text || `spillover exited with ${out.code}` };
}

export type MoveResult =
  | { kind: "moved"; record: ConnectionMoveRecord; message: string }
  /** It failed on the way and was put back in Herdr (or could not be: see the message). */
  | { kind: "rolledBack"; record: ConnectionMoveRecord; message: string }
  /** The chat is working or waiting: ask, then run again with --force. */
  | { kind: "busy"; message: string }
  /** Nothing was changed. */
  | { kind: "refused"; message: string };

export function moveResult(out: { ok: boolean; code: number; stdout: string; stderr: string }): MoveResult {
  let parsed: (ConnectionMoveRecord & { outcome?: undefined }) | { outcome: string; message: string } | undefined;
  try { parsed = JSON.parse(out.stdout); } catch { parsed = undefined; }
  if (parsed && "outcome" in parsed && parsed.outcome) {
    return { kind: parsed.outcome === "busy" ? "busy" : "refused", message: parsed.message };
  }
  if (parsed && "status" in parsed) {
    const record = parsed as ConnectionMoveRecord;
    if (record.status === "moved") {
      const warning = record.warning ? ` ${record.warning}` : "";
      return { kind: "moved", record, message: `${record.title} now runs in Orca${record.account ? ` on ${record.account}` : ""}.${warning}` };
    }
    return { kind: "rolledBack", record, message: record.reason ?? "The move did not finish." };
  }
  const text = (out.stderr || out.stdout).trim().replace(/^error:\s*/, "");
  return { kind: "refused", message: text || `spillover exited with ${out.code}` };
}

/** A setting's value and where it came from, for one line under the field. */
export function settingNote(s: ConnectionSetting): string {
  const where = { chosen: "chosen here", environment: "from the environment", found: "found automatically", missing: "not found" }[s.source];
  if (!s.value) return s.key === "socket" ? "Herdr's default socket" : where;
  return `${s.value} (${where})`;
}

/** Herdr's Claude chats with a known folder, which are the ones Orca can continue. */
export function movableChats(r: ConnectionReport): { space: string; chat: ConnectionChat }[] {
  if (r.tool !== "herdr" || !r.reachable) return [];
  return r.spaces.flatMap((s) => s.chats.filter((c) => c.kind === "claude" && c.folder).map((chat) => ({ space: s.name, chat })));
}

/** The dot: a tool that is not on this computer is no error. */
export function reportTone(r: ConnectionReport | undefined): Tone {
  return !r || r.notFound ? "neutral" : r.reachable ? "positive" : "negative";
}

/** One line for a report: reachable with what it holds, not found, or why not. */
export function reportSummary(r: ConnectionReport): string {
  const name = r.tool === "herdr" ? "Herdr" : "Orca";
  if (r.notFound) return `${name}: not found`;
  if (!r.reachable) return `${name} is not reachable: ${r.reason ?? "no answer"}.`;
  const chats = r.spaces.reduce((n, s) => n + s.chats.length, 0);
  const plural = (n: number, w: string) => `${n} ${w}${n === 1 ? "" : "s"}`;
  const parts = [plural(r.spaces.length, r.tool === "herdr" ? "space" : "workspace"), plural(chats, "chat")];
  if (r.tool === "orca") parts.push(plural(r.bots.length, "bot"));
  return `${name}${r.version ? ` ${r.version}` : ""} is reachable: ${parts.join(", ")}.`;
}
