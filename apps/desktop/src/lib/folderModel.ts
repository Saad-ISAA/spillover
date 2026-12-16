// What a folder's chats run on (the CLI's `folder model`), as Folders & bots shows it.
import type { Folder, FolderModelChoice, RunsOn } from "./types";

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
  const own = (f: Folder) => f.assigned || f.runsOn?.setOn === f.path;
  return { set: folders.filter(own), recent: folders.filter((f) => f.recent && !own(f)) };
}
