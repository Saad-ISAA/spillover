<script lang="ts">
  import { app } from "../lib/app.svelte";
  import { fmt, windowOf } from "../lib/fmt";
  import { FolderProbe } from "../lib/folderProbe.svelte";
  import { limitLine } from "../lib/autoAccounts";
  import { listedFolders } from "../lib/folderModel";
  import type { ConnectionTool } from "../lib/types";
  import Page from "../components/Page.svelte";
  import Tabs from "../components/Tabs.svelte";
  import FolderTab from "./FolderTab.svelte";
  import Monogram from "../components/Monogram.svelte";
  import MeterBar from "../components/MeterBar.svelte";
  import Notice from "../components/Notice.svelte";
  import Icon from "../components/Icon.svelte";
  import AppIcon from "../components/AppIcon.svelte";
  import SectionHeader from "../components/SectionHeader.svelte";
  import AccountMenu from "../components/AccountMenu.svelte";
  import FolderModelMenu from "../components/FolderModelMenu.svelte";
  import McpFolderMenu from "../components/McpFolderMenu.svelte";
  import AssignFolderMenu from "../components/AssignFolderMenu.svelte";
  import Dropdown, { action, divider, type DropdownItem } from "../components/Dropdown.svelte";

  const tab = $derived(app.tab("folders", "folders") as "folders" | ConnectionTool);

  let probePath = $state("");
  const probe = new FolderProbe(app);
  $effect(() => {
    void app.state; // replaced on every refresh: the folder's account or model may have changed
    return probe.follow(probePath.trim());
  });

  const listed = $derived(listedFolders(app.state?.folders ?? []));
  const assigned = $derived(listed.set);
  const recent = $derived(listed.recent.slice(0, 15));
  const unassigned = $derived(app.state?.policy.unassigned);
  const unassignedName = $derived(
    !unassigned ? `Your normal login (${app.defaultName})` : unassigned === "auto" ? "Auto (most room)" : (app.account(unassigned)?.name ?? `Your normal login (${app.defaultName})`),
  );

  function assignedProfile(path: string): string | undefined {
    const r = app.folder(path)?.resolution;
    return r?.kind === "routed" ? r.profileId : undefined;
  }
</script>

<Page title="Folders & bots" subtitle="A folder's account and model also apply to everything inside it.">
  {#snippet actions()}
    {#if tab === "folders"}<AssignFolderMenu bordered />
    {:else}<button class="btn-quiet" disabled={app.folderTabs[tab].waiting} onclick={() => void app.askFolderTab(tab)}>Refresh</button>{/if}
  {/snippet}

  <Tabs label="Folders & bots" value={tab} onchange={(v) => (app.tabs.folders = v)}
    options={[{ value: "folders", title: "Folders" }, { value: "orca", title: "Orca bots" }, { value: "herdr", title: "Herdr spaces" }]} />

  {#if tab !== "folders"}
    {#key tab}<FolderTab tool={tab} />{/key}
  {:else}
    <div class="row" style="gap:8px">
      <span class="t-body c-muted">Folders without an assignment use</span>
      <Dropdown title={unassignedName} look="chip" help="Applies to every folder you have not assigned" items={() => {
        const items: DropdownItem[] = [
          action(`Your normal login (${app.defaultName})`, () => app.setUnassigned(undefined), !unassigned),
          action("Auto (most room)", () => app.setUnassigned("auto"), unassigned === "auto"),
          divider,
        ];
        for (const a of app.accounts.filter((x) => !x.isDefault)) items.push(action(a.name, () => app.setUnassigned(a.id), unassigned === a.id));
        return items;
      }} />
    </div>

    {#if app.state?.routesProblem}
      <Notice icon="refused" tone="negative" text="Folder assignments cannot be read: {app.state.routesProblem} Claude refuses to start in any folder until this is fixed, so no session silently uses the wrong account.">
        {#snippet action()}<button class="btn-link" onclick={() => (app.section = "health")}>Health</button>{/snippet}
      </Notice>
    {/if}

    {#if app.state?.folderModelsProblem}
      <Notice icon="refused" tone="negative" text="The folders' models cannot be read: {app.state.folderModelsProblem}. Every folder runs Claude as usual until folder-models.json is fixed or removed." />
    {/if}

    {#if app.state?.folderServersProblem}
      <Notice icon="warning" tone="warning" text="The file that says which tool servers folders leave out can't be used: {app.state.folderServersProblem}. Chats start with every tool server until folder-servers.json is fixed or removed." />
    {/if}

    <div class="col" style="gap:8px">
      <SectionHeader title="Assigned" large>
        {#snippet trailing()}<span class="t-meta c-faint">{fmt.plural(assigned.length, "folder")}</span>{/snippet}
      </SectionHeader>
      {#if !assigned.length}
        <div class="dashed t-body c-muted">Nothing assigned yet. Every folder uses the choice above.</div>
      {/if}
      <div class="col">
        {#each assigned as f, i (f.path)}
          {#if i > 0}<div class="rule"></div>{/if}
          {@render folderRow(f.path, f.assigned)}
        {/each}
      </div>
    </div>

    {#if recent.length}
      <div class="col" style="gap:8px">
        <SectionHeader title="Recently opened in VS Code" large />
        <div class="col">
          {#each recent as f, i (f.path)}
            {#if i > 0}<div class="rule"></div>{/if}
            {@render folderRow(f.path, false)}
          {/each}
        </div>
      </div>
    {/if}

    <div class="panel" style="padding:20px">
      <span class="t-section">Which account will Claude use here?</span>
      <div class="row" style="gap:8px">
        <input class="field" style="flex:1" placeholder="Folder path" bind:value={probePath} />
        <button class="btn-quiet" onclick={async () => { const p = await app.chooseFolder(); if (p) probePath = p; }}>Choose…</button>
      </div>
      {#if probePath && probe.resolution}
        {@const r = probe.resolution.resolution}
        {#if r.kind === "unrouted"}
          <Notice icon="person" tone="neutral" text="No assignment: your normal login ({app.defaultName})." />
        {:else if r.kind === "routed"}
          <Notice icon="success" tone="positive" text="{app.account(r.profileId)?.name ?? r.profileId}, via {fmt.shortFolder(r.via ?? '')}." />
        {:else}
          <Notice icon="failure" tone="negative" text="Claude would refuse to start: {r.message}" />
        {/if}
        {#if probe.runsOn}
          <div class="row" style="gap:8px">
            <FolderModelMenu folder={probePath.trim()} runsOn={probe.runsOn} />
            <span class="t-meta c-muted">{probe.runsOn.summary}</span>
          </div>
        {/if}
      {/if}
    </div>

    <span class="t-meta c-faint">Switching a folder gives new Claude chats there the new account. Chats already open move to it after their current reply. Switching a folder to Auto keeps it on the account it uses now until that account is full. A folder's model applies to chats started from then on: chats already open keep theirs until they restart. A tier sends the folder's chats to other model providers, and runs on its Claude model while delegating is paused.</span>
  {/if}
</Page>

{#snippet folderRow(path: string, isAssigned: boolean)}
  {@const pid = assignedProfile(path)}
  {@const f = app.folder(path)}
  {@const limit = limitLine(f, app.now)}
  <div class="frow">
    {#if pid}<Monogram id={pid} size={22} />{:else}<span class="ficon"><Icon name="folder" size={14} stroke={1.7} color="var(--faint)" /></span>{/if}
    <div class="col" style="gap:1px;min-width:0;flex:1">
      <span class="t-body truncate">{fmt.folderName(path)}</span>
      <span class="t-meta c-faint truncate">{fmt.parentFolder(path)}</span>
      {#if limit}<span class="t-meta truncate" style="color:var({limit.warn ? '--warning' : '--muted'})" title={[limit.text, ...(f?.autoAccounts?.notes ?? [])].join("\n")}>{limit.text}</span>{/if}
    </div>
    <div class="openin">{#each f?.openIn ?? [] as e}<AppIcon editor={e} size={16} />{/each}</div>
    {#if pid}
      {@const a = app.account(pid)}
      <div class="usage" title="{a?.name}: session and weekly limits used">
        {#each [["5h", windowOf(a, "five_hour")], ["7d", windowOf(a, "seven_day")]] as [label, w]}
          {@const win = w as ReturnType<typeof windowOf>}
          <div class="col" style="gap:2px;width:70px">
            <div class="row t-meta tnum" style="gap:3px">
              <span class="c-faint">{label}</span>
              <span style="color:{win?.capReached ? 'var(--warning)' : 'var(--muted)'}">{win ? fmt.percent(win.used) : "–"}</span>
            </div>
            <MeterBar percent={win?.used} height={3} />
          </div>
        {/each}
      </div>
    {:else}
      <div style="width:150px"></div>
    {/if}
    <div class="mcp"><FolderModelMenu folder={path} runsOn={f?.runsOn} /><McpFolderMenu folder={path} /></div>
    <div class="menu"><AccountMenu folder={path} /></div>
    <Dropdown title="More" look="icon" items={() => {
      const items: DropdownItem[] = [
        action("Open in VS Code", () => app.openInEditor(path)),
        action("Show in file manager", () => app.reveal(path)),
      ];
      if (pid) items.push(action(`Open a terminal here as ${app.account(pid)?.name ?? pid}`, () => app.openShell(pid, path)));
      if (isAssigned) items.push(divider, action("Remove assignment", () => app.unassign(path)));
      return items;
    }} />
  </div>
{/snippet}

<style>
  .dashed { min-height: 44px; display: flex; align-items: center; padding: 0 12px; border: 1px dashed var(--border); border-radius: 8px; }
  .frow { display: flex; align-items: center; gap: 12px; padding: 9px 0; }
  .ficon { width: 22px; display: flex; justify-content: center; flex: none; }
  .openin { width: 40px; display: flex; justify-content: flex-end; gap: 3px; flex: none; }
  .usage { width: 150px; display: flex; gap: 10px; flex: none; }
  .mcp { width: 160px; display: flex; flex-direction: column; align-items: flex-end; gap: 4px; flex: none; }
  .menu { width: 190px; display: flex; justify-content: flex-end; flex: none; }
</style>
