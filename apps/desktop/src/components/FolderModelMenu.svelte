<script lang="ts">
  // What a folder's chats run on. A tier sends them to other providers, so it is asked about first.
  import { app } from "../lib/app.svelte";
  import { modelChecked, modelHelp, modelLabel, offeredModels } from "../lib/folderModel";
  import type { FolderModelChoice, RunsOn } from "../lib/types";
  import Dropdown, { action, divider, type DropdownItem } from "./Dropdown.svelte";
  import Modal from "./Modal.svelte";

  let { folder, runsOn, onchange }: { folder: string; runsOn: RunsOn | undefined; onchange?: () => void } = $props();

  const choices = $derived(app.state?.folderModelChoices ?? []);
  let asking = $state<FolderModelChoice | undefined>(undefined);

  async function set(id: string | undefined, accepted = false) {
    asking = undefined;
    await app.setFolderModel(folder, id, accepted);
    onchange?.();
  }
</script>

{#if runsOn && choices.length}
  <Dropdown title={modelLabel(runsOn, choices)} look="chip" help={modelHelp(runsOn)} items={() => {
    const items: DropdownItem[] = [];
    for (const c of offeredModels(choices, runsOn)) {
      if (c.warning && !items.includes(divider)) items.push(divider);
      items.push(action(c.warning ? `${c.title} (other providers)…` : c.title, () => (c.warning ? (asking = c) : void set(c.id)), modelChecked(runsOn, folder, c.id)));
    }
    if (runsOn.setOn === folder) items.push(divider, action("Follow the folders above", () => void set(undefined)));
    return items;
  }} />
{/if}

{#if asking}
  {@const c = asking}
  <Modal width={420} onclose={() => (asking = undefined)}>
    <div class="col" style="gap:6px">
      <span class="t-section">Run this folder on the {c.title}?</span>
      <span class="t-meta c-faint">{folder}</span>
      <span class="t-body c-muted">{c.warning}</span>
    </div>
    <div class="row" style="gap:8px">
      <span class="spacer"></span>
      <button class="btn-quiet" onclick={() => (asking = undefined)}>Cancel</button>
      <button class="btn-primary" onclick={() => void set(c.id, true)}>Send chats to other providers</button>
    </div>
  </Modal>
{/if}
