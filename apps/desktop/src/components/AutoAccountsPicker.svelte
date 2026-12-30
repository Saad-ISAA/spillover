<script lang="ts">
  // Auto for a folder: the accounts it may use, all ticked unless the folder already has a choice.
  import { onMount } from "svelte";
  import { app } from "../lib/app.svelte";
  import { choice, consequences, hint, origin, ticked } from "../lib/autoAccounts";
  import { fmt } from "../lib/fmt";
  import type { Resolution } from "../lib/types";
  import Checkbox from "./Checkbox.svelte";
  import Modal from "./Modal.svelte";
  import Notice from "./Notice.svelte";

  let { folder, moveOpen = true, onclose }: { folder: string; moveOpen?: boolean; onclose: () => void } = $props();
  const limit = $derived(app.folder(folder)?.autoAccounts);
  // Asked of the core, also for a folder the app does not list. Nothing can be saved before the
  // answer: every account ticked would take the folder's choice away.
  let start = $state<Resolution | "asking" | undefined>("asking");
  let on = $state<string[]>([]);
  onMount(async () => {
    const answer = await app.which(folder);
    if (answer) on = ticked(app.accounts, answer.autoChoice);
    start = answer;
  });
  const chosen = $derived(choice(app.accounts, on));

  function toggle(id: string, tick: boolean) {
    on = tick ? [...on, id] : on.filter((x) => x !== id);
  }
  function save() {
    void app.setAuto(folder, chosen, moveOpen);
    onclose();
  }
</script>

<Modal width={420} {onclose}>
  <div class="col" style="gap:4px">
    <span class="t-section">Auto for {fmt.folderName(folder)}</span>
    <span class="t-body c-muted">Auto keeps one account until it is full, then moves on to the one with the most room. It uses only the accounts ticked here.</span>
  </div>
  <div class="col" style="gap:10px">
    {#each app.accounts as a (a.id)}
      {@const about = on.includes(a.id) ? hint(a, limit) : undefined}
      <div class="col" style="gap:2px">
        <Checkbox label={a.isDefault ? `${a.name} (your normal login)` : a.name} checked={on.includes(a.id)} disabled={typeof start !== "object"} onchange={(v) => toggle(a.id, v)} />
        {#if about}<span class="t-meta about">{about}</span>{/if}
      </div>
    {/each}
  </div>
  {#if typeof start === "object"}
    {#each origin(app.accounts, on, start.autoChoice) as text}<span class="t-meta c-muted">{text}</span>{/each}
  {/if}
  {#if start === "asking"}
    <span class="t-meta c-faint">Reading the folder's accounts…</span>
  {:else if !start}
    <Notice icon="warning" tone="warning" text="Spillover could not read which accounts this folder has. See Health." />
  {:else if !on.length}
    <Notice icon="warning" tone="warning" text="Choose at least one account." />
  {:else if chosen === "all"}
    <span class="t-meta c-faint">Every account, also ones you add later.</span>
  {/if}
  {#each consequences(app.accounts, on, app.state?.policy.moveOpenChats ?? true) as c}
    {#if c.warn}<Notice icon="warning" tone="warning" text={c.text} />{:else}<span class="t-meta c-muted">{c.text}</span>{/if}
  {/each}
  <div class="row" style="gap:8px;justify-content:flex-end">
    <button class="btn-quiet" onclick={onclose}>Cancel</button>
    <button class="btn-primary" disabled={!on.length} onclick={save}>Use Auto</button>
  </div>
</Modal>

<style>
  .about { color: var(--warning); padding-left: 20px; }
</style>
