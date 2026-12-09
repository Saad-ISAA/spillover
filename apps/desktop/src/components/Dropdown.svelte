<script lang="ts" module>
  export type DropdownItem =
    | { kind: "action"; title: string; checked?: boolean; run: () => void }
    | { kind: "divider" }
    | { kind: "note"; title: string };
  export const action = (title: string, run: () => void, checked?: boolean): DropdownItem => ({ kind: "action", title, run, checked });
  export const divider: DropdownItem = { kind: "divider" };
  export const note = (title: string): DropdownItem => ({ kind: "note", title });
</script>

<script lang="ts">
  // The app's one dropdown: a control drawn in the app's own tokens that opens a native menu, so
  // keyboard navigation and accessibility stay the desktop's.
  import { CheckMenuItem, Menu, MenuItem, PredefinedMenuItem } from "@tauri-apps/api/menu";
  import { LogicalPosition } from "@tauri-apps/api/dpi";
  import Icon from "./Icon.svelte";

  let { title, look = "field", help, items, icon = "more" }: {
    title: string; look?: "field" | "chip" | "link" | "icon"; help?: string; items: () => DropdownItem[]; icon?: any;
  } = $props();

  let el: HTMLButtonElement;

  async function present() {
    const entries = [];
    for (const item of items()) {
      if (item.kind === "divider") entries.push(await PredefinedMenuItem.new({ item: "Separator" }));
      else if (item.kind === "note") entries.push(await MenuItem.new({ text: item.title, enabled: false }));
      else if (item.checked !== undefined) {
        const run = item.run;
        entries.push(await CheckMenuItem.new({ text: item.title, checked: item.checked, action: () => setTimeout(run) }));
      } else {
        const run = item.run;
        entries.push(await MenuItem.new({ text: item.title, action: () => setTimeout(run) }));
      }
    }
    const menu = await Menu.new({ items: entries });
    const r = el.getBoundingClientRect();
    await menu.popup(new LogicalPosition(r.left, r.bottom + 4));
  }
</script>

<button bind:this={el} class="dd {look}" title={help ?? title} aria-label={title} onclick={present}>
  {#if look === "icon"}
    <Icon name={icon} size={14} stroke={2.2} />
  {:else}
    <span class="truncate">{title}</span>
    <Icon name="chevron-down" size={9} stroke={3} color="currentColor" />
  {/if}
</button>

<style>
  .dd { display: inline-flex; align-items: center; gap: 5px; white-space: nowrap; flex: none; border: 0; max-width: 100%; }
  .dd :global(svg:last-child) { opacity: 0.55; flex: none; }
  .field {
    font-size: var(--t-body); font-weight: 500; color: var(--text); height: 26px; padding: 0 10px;
    background: var(--sheet); border: 1px solid var(--border); border-radius: 7px;
  }
  .chip {
    font-size: var(--t-meta); font-weight: 500; color: var(--text); height: 22px; padding: 0 8px;
    background: var(--sheet); border: 1px solid var(--border); border-radius: 6px;
  }
  .field:hover, .chip:hover { background: var(--raised); }
  .field:active, .chip:active { background: var(--active); }
  .link { font-size: var(--t-meta); font-weight: 500; color: var(--data); background: none; padding: 0; }
  .link:active { opacity: 0.6; }
  .icon {
    width: 26px; height: 26px; justify-content: center; border-radius: 7px; background: transparent; color: var(--muted);
  }
  .icon :global(svg:last-child) { opacity: 1; }
  .icon:hover { background: var(--active); color: var(--text); }
</style>
