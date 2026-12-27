<script lang="ts">
  // What a folder's chats run on. A tier sends them to other providers, so it is asked about first.
  import { app } from "../lib/app.svelte";
  import {
    ACCOUNT_CHOICES, ANY_ACCOUNT_NOTE, accountsHelp, accountsLabel, accountsOf, modelChecked, modelHelp, modelLabel, offeredModels, showsAccounts,
  } from "../lib/folderModel";
  import type { FolderModelChoice, RunsOn } from "../lib/types";
  import Dropdown, { action, divider, type DropdownItem } from "./Dropdown.svelte";
  import Modal from "./Modal.svelte";

  let { folder, runsOn }: { folder: string; runsOn: RunsOn | undefined } = $props();

  const choices = $derived(app.state?.folderModelChoices ?? []);
  let asking = $state<FolderModelChoice | undefined>(undefined);

  async function set(id: string | undefined, accepted = false) {
    asking = undefined;
    await app.setFolderModel(folder, id, accepted);
  }
</script>

{#if runsOn && choices.length}
  <span class="fm">
  <Dropdown title={modelLabel(runsOn, choices)} look="chip" help={modelHelp(runsOn)} items={() => {
    const items: DropdownItem[] = [];
    for (const c of offeredModels(choices, runsOn)) {
      if (c.warning && !items.includes(divider)) items.push(divider);
      items.push(action(c.warning ? `${c.title} (other providers)…` : c.title, () => (c.warning ? (asking = c) : void set(c.id)), modelChecked(runsOn, folder, c.id)));
    }
    if (runsOn.setOn === folder) items.push(divider, action("Follow the folders above", () => void set(undefined)));
    return items;
  }} />
  {#if showsAccounts(runsOn, folder)}
    {@const r = runsOn}
    <Dropdown title={accountsLabel(r)} look="chip" help={accountsHelp(r)}
      items={() => ACCOUNT_CHOICES.map((a) => action(a.title, () => void app.setFolderAccounts(folder, a.id), accountsOf(r) === a.id))} />
    {#if accountsOf(r) === "any"}<span class="t-meta c-faint note">{ANY_ACCOUNT_NOTE}</span>{/if}
  {/if}
  </span>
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

<style>
  .fm { display: inline-flex; flex-direction: column; align-items: flex-end; gap: 4px; }
  .note { max-width: 190px; text-align: right; }
</style>
