import { Window } from "@tauri-apps/api/window";

/** True while a window is on screen (minimised counts). When that can't be told, true: polling too
 *  much is better than a window that stops updating. */
export async function onScreen(label: "main" | "popover"): Promise<boolean> {
  try {
    const w = await Window.getByLabel(label);
    return w ? await w.isVisible() : false;
  } catch {
    return true;
  }
}
