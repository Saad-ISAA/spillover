<script lang="ts">
  // Which tool servers a folder's chats start without; a ticked one is left out.
  import { onMount } from "svelte";
  import { app } from "../lib/app.svelte";
  import { ABOUT, OPEN_CHATS, inherited, origin } from "../lib/folderServers";
  import { fmt } from "../lib/fmt";
  import type { FolderServersAnswer } from "../lib/types";
  import Checkbox from "./Checkbox.svelte";
  import Modal from "./Modal.svelte";
  import Notice from "./Notice.svelte";

  let { folder, onclose }: { folder: string; onclose: () => void } = $props();
  let answer = $state<FolderServersAnswer | "asking" | undefined>("asking");
  let out = $state<string[]>([]);
  onMount(async () => {
    const a = await app.folderServers(folder);
    out = a?.choice?.leaveOut ?? [];
    answer = a;
  });
  const known = $derived(typeof answer === "object" ? answer : undefined);
  const from = $derived(known && inherited(known));

  function save(names: string[] | undefined) {
    void app.leaveOutServers(folder, names);
    onclose();
  }
</script>

<Modal width={440} {onclose}>
  <div class="col" style="gap:4px">
    <span class="t-section">Leave out tool servers in {fmt.folderName(folder)}</span>
    <span class="t-body c-muted">{ABOUT}</span>
  </div>
  {#if answer === "asking"}
    <span class="t-meta c-faint">Reading the folder's tool servers…</span>
  {:else if !known}
    <Notice icon="warning" tone="warning" text="Spillover could not read this folder's tool servers. See Health." />
  {:else}
    {#if known.problem}<Notice icon="warning" tone="warning" text="The file with the saved choices can't be used ({known.problem}), so chats start with every tool server." />{/if}
    {#if !known.servers.length}<span class="t-body c-muted">No tool servers are set up for this folder.</span>{/if}
    <div class="col list">
      {#each known.servers as s (s.name)}
        {@const ticked = out.includes(s.name)}
        <div class="col" style="gap:2px">
          <Checkbox label={s.name} checked={ticked} onchange={(v) => (out = v ? [...out, s.name] : out.filter((n) => n !== s.name))} />
          <span class="t-meta c-faint about">{origin(s)}</span>
          {#if ticked && s.warning}<span class="t-meta about warn">{s.warning}</span>{/if}
        </div>
      {/each}
    </div>
    {#if known.underMcp}<span class="t-meta c-muted">{known.underMcp}</span>{/if}
    {#if from}<span class="t-meta c-muted">{from}</span>{/if}
    <span class="t-meta c-muted">{OPEN_CHATS}</span>
  {/if}
  <div class="row" style="gap:8px">
    {#if known?.choice?.own}<button class="btn-link" onclick={() => save(undefined)}>Follow the folders above</button>{/if}
    <span class="spacer"></span>
    <button class="btn-quiet" onclick={onclose}>Cancel</button>
    <button class="btn-primary" disabled={!known || !!known.problem} onclick={() => save(out)}>Save</button>
  </div>
</Modal>

<style>
  .list { gap: 10px; max-height: 50vh; overflow-y: auto; padding-right: 14px; }
  .about { padding-left: 20px; }
  .warn { color: var(--warning); }
</style>
