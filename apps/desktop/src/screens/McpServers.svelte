<script lang="ts">
  // MCP servers that sign in once for this computer: every chat on every account gets them.
  // One server can be listed more than once, each entry with its own sign-in.
  import { app } from "../lib/app.svelte";
  import type { McpLogin } from "../lib/types";
  import Page from "../components/Page.svelte";
  import Pill from "../components/Pill.svelte";
  import Notice from "../components/Notice.svelte";

  const mcp = $derived(app.state?.mcpLogins);
  let name = $state("");
  let url = $state("");
  let renaming = $state<string | undefined>(undefined);
  let newName = $state("");

  async function add() {
    const n = name.trim(), u = url.trim();
    if (!n || !u) return;
    await app.mcp(["add", n, u], `Added ${n}. Sign it in next.`);
    name = "";
    url = "";
  }

  /** Same address, a new entry: another account on the same server. */
  function another(s: McpLogin) {
    const used = new Set((mcp?.servers ?? []).map((x) => x.name));
    let i = 2;
    while (used.has(`${s.name}-${i}`)) i++;
    name = `${s.name}-${i}`;
    url = s.address;
    document.getElementById("mcp-name")?.focus();
  }

  async function rename(s: McpLogin) {
    const n = newName.trim();
    renaming = undefined;
    if (n && n !== s.name) await app.mcp(["rename", s.name, n], `Renamed to ${n}.`);
  }
</script>

<Page title="MCP servers" subtitle="Sign in to an MCP server once for this computer instead of once per account. Every chat on every account gets the servers signed in here. Add a server again under another name to use a second account on it.">
  <div class="panel col" style="padding:16px;gap:10px">
    <span class="t-section">Add a server</span>
    <div class="row" style="gap:8px">
      <input id="mcp-name" class="field" style="width:180px" placeholder="name, e.g. cloudflare-work" bind:value={name} />
      <input class="field" style="flex:1" placeholder="https://example.com/mcp" bind:value={url} onkeydown={(e) => { if (e.key === "Enter") void add(); }} />
      <button class="btn-primary" disabled={!name.trim() || !url.trim()} onclick={add}>Add</button>
    </div>
    <span class="t-meta c-faint">The name becomes the start of its tools' names (mcp__name__…). Needs Node.js. Open chats get a newly signed-in server when they start again.</span>
  </div>

  {#if (mcp?.servers ?? []).length === 0}
    <Notice icon="info" tone="neutral" text="No servers sign in through Spillover yet. Add one above, or use one from your normal setup below." />
  {/if}

  {#each mcp?.servers ?? [] as s (s.name)}
    <div class="panel row" style="padding:14px 16px;gap:12px;align-items:center">
      <div class="col" style="gap:2px;flex:1;min-width:0">
        {#if renaming === s.name}
          <!-- svelte-ignore a11y_autofocus -->
          <input class="field" style="max-width:240px" bind:value={newName} autofocus
            onkeydown={(e) => { if (e.key === "Enter") void rename(s); if (e.key === "Escape") renaming = undefined; }}
            onblur={() => void rename(s)} />
        {:else}
          <span class="t-strong">{s.name}</span>
        {/if}
        <span class="t-meta c-faint truncate selectable">{s.address} · sign-in returns on port {s.port}</span>
      </div>
      {#if s.signedIn}
        <Pill text="Signed in" tone="positive" />
      {:else}
        <Pill text="Not signed in" tone="warning" />
      {/if}
      {#if s.signedIn}
        <button class="btn-quiet" onclick={() => app.mcp(["logout", s.name], `Signed ${s.name} out.`)}>Sign out</button>
      {:else}
        <button class="btn-primary" onclick={() => app.mcpLogin(s.name)}>Sign in</button>
      {/if}
      <button class="btn-quiet" onclick={() => { renaming = s.name; newName = s.name; }}>Rename</button>
      <button class="btn-quiet" title="Add this server again with another account" onclick={() => another(s)}>Another sign-in</button>
      <button class="btn-quiet tone-negative" onclick={() => app.mcp(["remove", s.name, "--forget"], `Removed ${s.name}.`)}>Remove</button>
    </div>
  {/each}

  {#if mcp?.candidates?.length}
    <div class="col" style="gap:8px;padding-top:6px">
      <span class="t-meta-strong c-muted">In your normal setup (signed in per account today)</span>
      {#each mcp.candidates as c (c.name)}
        <div class="panel row" style="padding:12px 16px;gap:12px;align-items:center">
          <div class="col" style="gap:2px;flex:1;min-width:0">
            <span class="t-body">{c.name}</span>
            <span class="t-meta c-faint truncate">{c.address}</span>
          </div>
          <button class="btn-quiet" onclick={() => app.mcp(["share", c.name], `${c.name} now signs in once for every account. Sign it in next.`)}>Use for every account</button>
        </div>
      {/each}
    </div>
  {/if}
</Page>
