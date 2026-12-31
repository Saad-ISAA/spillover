// What a folder's chats run on (the CLI's `folder model`), as Folders & bots shows it.
import type { Folder, FolderModelChoice, RunsOn, TierAccounts } from "./types";

export function modelLabel(r: RunsOn, choices: FolderModelChoice[]): string {
  if (r.setting === "usual") return "Model: as usual";
  const title = choices.find((c) => c.id === r.setting)?.title ?? r.setting;
  return `Model: ${title.replace(/^Claude /, "")}`;
}

/** The choices a folder's menu offers: the ops bot's chats only use Spillover's tools, so its folder
 *  is offered no tier. */
export function offeredModels(choices: FolderModelChoice[], r: RunsOn): FolderModelChoice[] {
  return r.opsBot ? choices.filter((c) => !c.warning) : choices;
}

export function modelHelp(r: RunsOn): string {
  const text = `${r.summary}. Applies to this folder and the folders below it.`;
  return r.opsBot ? `${text} This is the ops bot: its chats can use only Spillover's tools, so no tier is offered.` : text;
}

/** Only a setting on the folder itself is ticked: one from a folder above is inherited. */
export function modelChecked(r: RunsOn, folder: string, id: string): boolean {
  return r.setOn === folder && r.setting === id;
}

/** `id` undefined: follow the folders above again. `accepted`: the person said yes to the warning. */
export function folderModelArgs(folder: string, id: string | undefined, accepted = false): string[] {
  const args = ["folder", "model", folder];
  if (!id) return [...args, "--reset"];
  if (!id.startsWith("tier:")) return [...args, id];
  return [...args, "--tier", id.slice("tier:".length), ...(accepted ? ["--yes"] : [])];
}

/** The folders with a setting of their own (an account or a model), and the other recent ones. */
export function listedFolders(folders: Folder[]): { set: Folder[]; recent: Folder[] } {
  const own = (f: Folder) => f.assigned || f.runsOn?.setOn === f.path || !!f.leftOutServers?.own;
  return { set: folders.filter(own), recent: folders.filter((f) => f.recent && !own(f)) };
}

// MARK: Which Claude accounts a tier's chats may start on

export const ACCOUNT_CHOICES: { id: TierAccounts; title: string }[] = [
  { id: "own", title: "Folder's own account" },
  { id: "any", title: "Any account with the most limit left" },
  { id: "off", title: "Off" },
];

/** Said under the choice when it is "any". */
export const ANY_ACCOUNT_NOTE = "A chat's history stays on the account that ran it.";

/** The choice is offered on a folder whose own setting is a tier. */
export function showsAccounts(r: RunsOn | undefined, folder: string): boolean {
  return !!r && r.setOn === folder && r.setting.startsWith("tier:");
}

/** A folder set before there was a choice reads as its own account. */
export function accountsOf(r: RunsOn): TierAccounts {
  return r.accounts ?? "own";
}

export function accountsLabel(r: RunsOn): string {
  return { own: "Accounts: folder's own", any: "Accounts: any", off: "Accounts: off" }[accountsOf(r)];
}

export function accountsHelp(r: RunsOn): string {
  const which = {
    own: "Chats start on this folder's account when it is switched on for delegates and under its cap, otherwise on the providers.",
    any: "Chats start on the switched-on account with the most limit left, otherwise on the providers.",
    off: "Chats go to the providers; only the delegate command uses your Claude accounts.",
  }[accountsOf(r)];
  return r.account ? `${which} Now: ${r.account}.` : which;
}

export function folderAccountsArgs(folder: string, a: TierAccounts): string[] {
  return ["folder", "model", folder, "--accounts", a];
}
