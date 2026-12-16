// The Orca bots and Herdr spaces tabs of "Folders & bots": the same rules as the core's
// `FolderTabState`. What the rows are and which folder each has is the core's to say.
import type { ConnectionTool, FolderTab, FolderTabGroup } from "./types";

export const TAB_ROWS = 8;

/** One tab while the app runs. `asked` numbers the questions, so a late answer is told apart. */
export interface FolderTabState { answer?: FolderTab; waiting: boolean; asked: number }

export const newTab = (): FolderTabState => ({ waiting: false, asked: 0 });

/** The tab was opened, refreshed or switched on: the answer to take carries this number. */
export function askTab(t: FolderTabState): number {
  t.waiting = true;
  return ++t.asked;
}

/** The tab was left or switched off: whatever is still on its way is dropped. */
export function dropTab(t: FolderTabState) {
  t.asked++;
  t.waiting = false;
}

/** False when the answer came too late and was dropped. */
export function takeTab(t: FolderTabState, answer: FolderTab, asked: number): boolean {
  if (asked !== t.asked || !t.waiting) return false;
  t.answer = answer;
  t.waiting = false;
  return true;
}

export type Shown =
  | { kind: "checking" | "off" | "loading" }
  | { kind: "setUpFirst"; reason?: string }
  | { kind: "rows"; groups: FolderTabGroup[] };

/** The one rule for what a tab shows. */
export function shownTab(answer: FolderTab | undefined, on: boolean): Shown {
  if (!answer) return { kind: "checking" };
  if (!answer.setUp) return { kind: "setUpFirst", reason: answer.reason };
  if (!on) return { kind: "off" };
  return answer.groups ? { kind: "rows", groups: answer.groups } : { kind: "loading" };
}

export const tabArgs = (tool: ConnectionTool, on: boolean) => ["connect", tool, "--tab", on ? "on" : "off", "--json"];

/** What the program said. It exits 1 with its answer when the tool is not set up. */
export function tabAnswer(tool: ConnectionTool, out: { stdout: string; stderr: string }): FolderTab {
  try {
    const parsed = JSON.parse(out.stdout) as FolderTab;
    if (typeof parsed?.setUp === "boolean") return parsed;
  } catch { /* fall through */ }
  return { tool, setUp: false, reason: out.stderr.trim().replace(/^error:\s*/, "") || "Spillover did not answer." };
}

export const countRows = (groups: FolderTabGroup[]) => groups.reduce((n, g) => n + g.rows.length, 0);

/** The first `limit` rows, under their headings. */
export function firstRows(groups: FolderTabGroup[], limit = TAB_ROWS): FolderTabGroup[] {
  const out: FolderTabGroup[] = [];
  for (const g of groups) {
    const rows = g.rows.slice(0, limit);
    limit -= rows.length;
    if (rows.length) out.push({ ...g, rows });
  }
  return out;
}

/** The folders whose account and model the rows show. */
export const tabFolders = (t: FolderTabState) => (t.answer?.groups ?? []).flatMap((g) => g.rows.flatMap((r) => r.folder ?? []));
