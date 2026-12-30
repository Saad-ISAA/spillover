<script lang="ts">
  // "Assign a folder…": pick the account first, then the folder.
  import { app } from "../lib/app.svelte";
  import Dropdown, { action, divider, note, type DropdownItem } from "./Dropdown.svelte";

  import AutoAccountsPicker from "./AutoAccountsPicker.svelte";

  let { label = "Assign a folder…", bordered = false }: { label?: string; bordered?: boolean } = $props();

  let auto = $state<string | undefined>(undefined);

  async function pick(id: string) {
    const folder = await app.chooseFolder();
    if (folder && id === "auto") auto = folder;
    else if (folder) await app.assign(folder, id);
  }
</script>

<Dropdown title={label} look={bordered ? "field" : "link"} help="Give a folder its own account" items={() => {
  const accounts = app.accounts.filter((a) => !a.isDefault);
  if (!accounts.length) return [note("Add an account first")];
  const items: DropdownItem[] = [note("Pick the account, then choose the folder")];
  for (const a of accounts) items.push(action(`${a.name}…`, () => pick(a.id)));
  items.push(divider, action("Auto (most room)…", () => pick("auto")));
  return items;
}} />
{#if auto}<AutoAccountsPicker folder={auto} moveOpen={false} onclose={() => (auto = undefined)} />{/if}
