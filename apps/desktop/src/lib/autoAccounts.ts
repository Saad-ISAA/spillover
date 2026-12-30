// Auto limited to chosen accounts: what the picker shows and sends. Which account a folder gets is
// the core's business.
import { fmt } from "./fmt";
import type { Account, AutoAccounts, AutoChoice, Folder } from "./types";

/** Every account is `*`. A list keeps a comma at its end, so an account whose id is `all` is not
 *  read as every account. */
export function autoArgs(folder: string, accounts: "all" | string[]): string[] {
  return ["route", "set", folder, "auto", "--accounts", accounts === "all" ? "*" : `${accounts.join(",")},`];
}

/** The accounts ticked when the picker opens: the ones the folder starts from, or all of them. */
export function ticked(accounts: Account[], start?: AutoChoice): string[] {
  return accounts.map((a) => a.id).filter((id) => !start || start.accounts.includes(id));
}

/** Where the ticked accounts come from, and, once they are changed, which folders below keep them. */
export function origin(accounts: Account[], on: string[], start?: AutoChoice): string[] {
  if (!start) return [];
  const first = ticked(accounts, start);
  const same = first.length === on.length && first.every((id) => on.includes(id));
  return start.copiesNote && !same ? [start.note, start.copiesNote] : [start.note];
}

/** What to save: every account ticked is no limit, so accounts added later count too. */
export function choice(accounts: Account[], on: string[]): "all" | string[] {
  return accounts.every((a) => on.includes(a.id)) ? "all" : accounts.filter((a) => on.includes(a.id)).map((a) => a.id);
}

export const receivesMoves = (a: Account): boolean => !a.organization || a.autoMovesAllowed;

/** What a ticked account cannot do, beside its name. */
export function hint(a: Account, limit?: AutoAccounts): string | undefined {
  const problem = limit?.accounts.find((l) => l.id === a.id)?.problem;
  if (a.autoUnavailable || problem === "signedOut") return "Signed out: ignored until it is signed in";
  if (problem === "folderMissing") return "Its settings folder is missing: ignored";
  if (problem === "notInOrder") return "Not in Auto's order: ignored";
  if (!receivesMoves(a)) return "New chats only: automatic moves into it are off";
  return undefined;
}

/** What limiting Auto to `on` means for the folder's chats; empty when it is not limited. */
export function consequences(accounts: Account[], on: string[], movesOpenChats: boolean): { text: string; warn: boolean }[] {
  const chosen = accounts.filter((a) => on.includes(a.id));
  if (!chosen.length || choice(accounts, on) === "all") return [];
  const blocked = chosen.filter((a) => !receivesMoves(a));
  if (blocked.length === chosen.length) {
    return [{
      text: "Auto may not move chats into any of these accounts. A chat on one of them waits there when it is full, and a chat on another account cannot continue in this folder, until you allow automatic moves into them, under Accounts. No history is lost.",
      warn: true,
    }];
  }
  const out = [{
    text: movesOpenChats
      ? "Open chats on other accounts move to these when they are idle, once one has room. A reply in progress is never interrupted."
      : "Moving open chats is off, so open chats on other accounts stay where they are.",
    warn: false,
  }];
  if (blocked.length) {
    out.push({
      text: `Auto will not move chats into ${blocked.map((a) => a.name).join(", ")}. You can allow it under Accounts.`,
      warn: true,
    });
  }
  return out;
}

/** The line under a folder set to Auto with some accounts only. */
export function limitLine(f: Folder | undefined, now: Date): { text: string; warn: boolean } | undefined {
  const limit = f?.exact === "auto" ? f.autoAccounts : undefined;
  if (!limit) return undefined;
  const usable = limit.accounts.filter((a) => !a.problem);
  const only = `Only ${limit.accounts.map((a) => a.name).join(", ")}`;
  if (!usable.length) return { text: `${only} · none can be used`, warn: true };
  if (limit.allFull) return { text: `${only} · all full${limit.roomAt ? `, room ${fmt.moment(new Date(limit.roomAt), now)}` : ""}`, warn: true };
  const ignored = limit.accounts.length - usable.length;
  return { text: ignored ? `${only} · ${ignored} ignored` : only, warn: ignored > 0 };
}
