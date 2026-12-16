<script lang="ts">
  // Window shell: a stone frame holds the sidebar and toolbar; each section sits on a sheet one
  // tone step away, inset from the window's right and bottom edges.
  import { app } from "../lib/app.svelte";
  import { fmt } from "../lib/fmt";
  import type { Section } from "../lib/types";
  import BrandMark from "../components/BrandMark.svelte";
  import Icon from "../components/Icon.svelte";
  import Overview from "./Overview.svelte";
  import Accounts from "./Accounts.svelte";
  import Folders from "./Folders.svelte";
  import Sessions from "./Sessions.svelte";
  import Usage from "./Usage.svelte";
  import Setup from "./Setup.svelte";
  import McpServers from "./McpServers.svelte";
  import Delegates from "./Delegates.svelte";
  import Health from "./Health.svelte";

  const work: { id: Section; title: string }[] = [
    { id: "overview", title: "Overview" }, { id: "usage", title: "Usage" }, { id: "accounts", title: "Accounts" },
    { id: "folders", title: "Folders & bots" }, { id: "sessions", title: "Sessions" }, { id: "mcp", title: "MCP servers" },
    { id: "delegates", title: "Delegates" },
  ];
  const system: { id: Section; title: string }[] = [{ id: "setup", title: "Setup" }, { id: "health", title: "Health" }];

  function badge(s: Section): number {
    if (s === "setup") return app.state && (!app.routingConnected || app.editorWarning) ? 1 : 0;
    if (s === "sessions") return app.staleSessions.length;
    if (s === "mcp") return (app.state?.mcpLogins?.servers ?? []).filter((x) => !x.signedIn).length;
    if (s === "health") return app.health.filter((h) => h.status === "failure").length;
    return 0;
  }
  let sidebar = $state(true);
</script>

<div class="window">
  <div class="toolbar">
    <button class="icon-btn" title="Show or hide the sidebar" aria-label="Toggle sidebar" onclick={() => (sidebar = !sidebar)}><Icon name="sidebar" size={15} stroke={1.6} /></button>
    <span class="spacer"></span>
    <button class="icon-btn" title="Refresh logins, folders, limits and sessions" aria-label="Refresh" onclick={() => app.refreshAll()}><Icon name="refresh" size={13} stroke={2.4} /></button>
  </div>
  <div class="body">
    {#if sidebar}
      <nav class="sidebar">
        <div class="brand"><BrandMark size={18} /><span class="t-strong">Spillover</span></div>
        {#each work as s (s.id)}{@render row(s)}{/each}
        <div class="group t-meta-strong c-faint">System</div>
        {#each system as s (s.id)}{@render row(s)}{/each}
        <span class="spacer"></span>
        {#if app.state?.lastCapture}
          <div class="footer t-meta c-faint">Limits reported {fmt.relative(new Date(app.state.lastCapture), app.now)}</div>
        {/if}
      </nav>
    {/if}
    <main class="sheet">
      {#if app.loadError && !app.state}
        <div class="error t-body c-muted selectable">Spillover could not read its state: {app.loadError}</div>
      {:else if app.state}
        {#if app.section === "overview"}<Overview />
        {:else if app.section === "accounts"}<Accounts />
        {:else if app.section === "folders"}<Folders />
        {:else if app.section === "sessions"}<Sessions />
        {:else if app.section === "usage"}<Usage />
        {:else if app.section === "mcp"}<McpServers />
        {:else if app.section === "delegates"}<Delegates />
        {:else if app.section === "setup"}<Setup />
        {:else}<Health />{/if}
      {/if}
    </main>
  </div>
</div>

{#snippet row(s: { id: Section; title: string })}
  {@const active = app.section === s.id}
  {@const n = badge(s.id)}
  <button class="nav" class:active aria-current={active ? "page" : undefined} onclick={() => (app.section = s.id)}>
    <span class="nav-icon"><Icon name={s.id === "folders" ? "folder" : s.id} size={15} stroke={1.7} color={active ? "var(--text)" : "var(--muted)"} /></span>
    <span class="nav-title">{s.title}</span>
    <span class="spacer"></span>
    {#if n > 0}<span class="badge fig">{n}</span>{/if}
  </button>
{/snippet}

<style>
  .window { height: 100%; display: flex; flex-direction: column; background: var(--frame); }
  .toolbar { height: 50px; flex: none; display: flex; align-items: center; padding: 0 14px; }
  .body { flex: 1; display: flex; min-height: 0; }
  .sidebar { width: 196px; flex: none; display: flex; flex-direction: column; gap: 2px; padding: 6px 10px 12px; }
  .brand { display: flex; align-items: center; gap: 8px; padding: 0 10px 14px; color: var(--text); }
  .group { padding: 18px 10px 4px; }
  .footer { padding: 0 10px; }
  .nav {
    display: flex; align-items: center; gap: 9px; height: 30px; padding: 0 10px; border: 0; border-radius: 7px;
    background: transparent; color: var(--muted); font-size: var(--t-body); text-align: left;
  }
  .nav:hover { background: color-mix(in srgb, var(--active) 50%, transparent); }
  .nav.active { background: var(--active); color: var(--text); font-weight: 600; }
  .nav-icon { width: 18px; display: flex; justify-content: center; }
  .badge { font-size: var(--t-meta); font-weight: 700; color: var(--warning); }
  .sheet {
    flex: 1; min-width: 0; background: var(--sheet); border: 1px solid var(--border); border-radius: 14px;
    margin: 0 8px 8px 0; overflow: hidden;
  }
  .error { padding: 28px; }
</style>
