// Light, dark or the desktop's own setting, like the macOS app's Appearance preference.
import { app } from "./app.svelte";

const media = window.matchMedia("(prefers-color-scheme: dark)");

class Theme {
  systemDark = $state(media.matches);
  get dark(): boolean {
    return app.appearance === "dark" || (app.appearance === "system" && this.systemDark);
  }
}

export const theme = new Theme();
media.addEventListener("change", (e) => { theme.systemDark = e.matches; });

/** Keeps the document's theme attribute in step (call once per window, inside an effect root). */
export function followTheme() {
  $effect(() => {
    document.documentElement.dataset.theme = theme.dark ? "dark" : "light";
  });
}
