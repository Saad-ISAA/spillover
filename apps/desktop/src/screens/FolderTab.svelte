<script lang="ts">
  // Orca's bots or Herdr's spaces, in a folder row's columns. A row's account and model are its
  // folder's own settings, through the same menus. Opening the tab asks once; nothing else does.
  import { onMount, untrack } from "svelte";
  import { app } from "../lib/app.svelte";
  import { fmt } from "../lib/fmt";
  import { countRows, firstRows, shownTab } from "../lib/folderTab";
  import type { ConnectionTool, FolderTabRow } from "../lib/types";
  import Icon from "../components/Icon.svelte";
  import Monogram from "../components/Monogram.svelte";
  import Switch from "../components/Switch.svelte";
  import SectionHeader from "../components/SectionHeader.svelte";
  import AccountMenu from "../components/AccountMenu.svelte";
  import FolderModelMenu from "../components/FolderModelMenu.svelte";

  let { tool }: { tool: ConnectionTool } = $props();
  const text = $derived(tool === "orca"
    ? { name: "Orca", title: "Orca bots", noun: "bot", about: "Shows your Orca bots and the account and model each one's folder uses." }
    : { name: "Herdr", title: "Herdr spaces", noun: "space", about: "Shows your Herdr spaces and the account and model each one's folder uses." });
  const on = $derived(app.folderTabOn[tool]);
  const shown = $derived(shownTab(app.folderTabs[tool].answer, on));
  let all = $state(false);

  onMount(() => {
    const t = untrack(() => tool);
    void app.askFolderTab(t);
    return () => app.leaveFolderTab(t);
  });
</script>

{#snippet toggle()}
  <Switch checked={on} label="Show {text.title}" onchange={(v) => app.setFolderTab(tool, v)} />
{/snippet}

{#if shown.kind === "checking"}
  <span class="t-body c-muted">Checking {text.name}…</span>
{:else if shown.kind === "setUpFirst"}
  <div class="row" style="gap:12px">
    <span class="t-body c-muted" title={shown.reason}>Set up {text.name} first</span>
    <button class="btn-quiet" onclick={() => (app.section = "setup")}>Setup › Connections</button>
  </div>
{:else if shown.kind === "off"}
  <div class="row" style="gap:12px">
    <span class="t-body c-muted">{text.about}</span>
    <span class="spacer"></span>
    {@render toggle()}
  </div>
{:else}
  <div class="col" style="gap:8px">
    <SectionHeader title={text.title} large>
      {#snippet trailing()}
        <span class="row" style="gap:10px">
          {#if shown.kind === "rows"}<span class="t-meta c-faint">{fmt.plural(countRows(shown.groups), text.noun)}</span>{/if}
          {@render toggle()}
        </span>
      {/snippet}
    </SectionHeader>
    {#if shown.kind === "loading"}
      <span class="t-body c-muted">Reading {text.title}…</span>
    {:else if shown.kind === "rows"}
      {@const total = countRows(shown.groups)}
      {@const groups = all ? shown.groups : firstRows(shown.groups)}
      {#if !total}<span class="t-body c-muted">No {text.noun}s yet.</span>{/if}
      {#each groups as g, gi (gi)}
        <div class="col">
          {#if g.title}
            <div class="row group" style="gap:8px"><span class="t-meta-strong c-muted">{g.title}</span><span class="t-meta c-faint">{g.note}</span></div>
          {/if}
          {#each g.rows as r, i (i)}
            {#if i > 0}<div class="rule"></div>{/if}
            {@render row(r)}
          {/each}
        </div>
      {/each}
      {#if total > countRows(firstRows(shown.groups))}
        <div><button class="btn-link" onclick={() => (all = !all)}>{all ? "Show fewer" : `Show all (${total})`}</button></div>
      {/if}
    {/if}
  </div>
{/if}

{#snippet row(r: FolderTabRow)}
  {@const f = r.folder ? app.folder(r.folder) : undefined}
  <div class="trow">
    {#if f?.resolution.kind === "routed" && f.resolution.profileId}<Monogram id={f.resolution.profileId} size={22} />
    {:else}<span class="ticon"><Icon name={tool === "orca" ? "person" : "folder"} size={14} stroke={1.7} color="var(--faint)" /></span>{/if}
    <span class="t-body truncate" style="flex:1;min-width:0" title={r.note ?? (r.folder ? fmt.shortFolder(r.folder) : undefined)}>{r.name}</span>
    {#if f && r.folder}
      <div class="model"><FolderModelMenu folder={r.folder} runsOn={f.runsOn} /></div>
      <div class="menu"><AccountMenu folder={r.folder} /></div>
    {/if}
  </div>
{/snippet}

<style>
  .group { padding-top: 8px; align-items: baseline; }
  .trow { display: flex; align-items: center; gap: 12px; padding: 7px 0; min-height: 36px; }
  .ticon { width: 22px; display: flex; justify-content: center; flex: none; }
  .model { width: 130px; display: flex; justify-content: flex-end; flex: none; }
  .menu { width: 190px; display: flex; justify-content: flex-end; flex: none; }
</style>
