<script lang="ts">
  // MCP servers set up once for this computer: every chat on every account gets them. An entry
  // signs in, or takes a token. One server can be listed more than once, each with its own.
  import { app } from "../lib/app.svelte";
  import type { McpCandidate, McpLocalServer, McpLogin } from "../lib/types";
  import { shareLocalArgs, shareLocalLabel, sharedLocalMessage } from "../lib/mcpLocal";
  import { mcpServerNote } from "../lib/mcpServer";
  import Modal from "../components/Modal.svelte";
  import Page from "../components/Page.svelte";
  import Pill from "../components/Pill.svelte";
  import Notice from "../components/Notice.svelte";
  import Dropdown, { action } from "../components/Dropdown.svelte";

  const mcp = $derived(app.state?.mcpLogins);
  const own = $derived(app.state?.mcpServer ? mcpServerNote(app.state.mcpServer) : undefined);
  let name = $state("");
  let url = $state("");
  let token = $state("");
  /** Candidate being moved in, and the name it gets. */
  let moving = $state<string | undefined>(undefined);
  let moveName = $state("");
  let renaming = $state<string | undefined>(undefined);
  let newName = $state("");
  /** Folder-only server waiting for the user's yes. */
  let sharingLocal = $state<McpLocalServer | undefined>(undefined);

  async function shareLocal(s: McpLocalServer) {
    sharingLocal = undefined;
    await app.mcp(shareLocalArgs(s), sharedLocalMessage(s));
  }

  async function add() {
    const n = name.trim(), u = url.trim();
    if (!n || !u) return;
    const t = token.trim();
    if (t) await app.mcp(["add", n, u, "--token-stdin"], `Added ${n} with its token.`, t);
    else await app.mcp(["add", n, u], `Added ${n}. Sign it in next.`);
    name = "";
    url = "";
    token = "";
  }

  async function moveIn(c: McpCandidate) {
    const n = moveName.trim() || c.name;
    moving = undefined;
    await app.mcp(["share", c.id, "--as", n],
      c.token ? `${n} is now given to every account.` : `${n} now signs in once for every account. Sign it in next.`);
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

<Page title="MCP servers" subtitle="Set up an MCP server once for this computer instead of once per account. Every chat on every account gets the servers ready here. Add a server again under another name to use a second account on it. Choose which folders get a server on the Folders & bots page.">
  <div class="panel col" style="padding:16px;gap:10px">
    <span class="t-section">Add a server</span>
    <div class="row" style="gap:8px">
      <input id="mcp-name" class="field" style="width:180px" placeholder="name, e.g. cloudflare-work" bind:value={name} />
      <input class="field" style="flex:1" placeholder="https://example.com/mcp" bind:value={url} onkeydown={(e) => { if (e.key === "Enter") void add(); }} />
      <input class="field" style="width:180px" type="password" autocomplete="off" placeholder="token (optional)" bind:value={token} onkeydown={(e) => { if (e.key === "Enter") void add(); }} />
      <button class="btn-primary" disabled={!name.trim() || !url.trim()} onclick={add}>Add</button>
    </div>
    <span class="t-meta c-faint">The name becomes the start of its tools' names (mcp__name__…). Leave the token empty for a server you sign in to (needs Node.js). A token is kept in an owner-only file and never shown again. Open chats get a new server when they start again.</span>
  </div>

  {#if (mcp?.servers ?? []).length === 0}
    <Notice icon="info" tone="neutral" text="No servers are set up in Spillover yet. Add one above, or move one in from your accounts below." />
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
        <span class="t-meta c-faint truncate selectable">{s.address} · {s.token ? "token" : `sign-in returns on port ${s.port}`}</span>
      </div>
      {#if s.token}
        <Pill text="Token" tone="positive" />
      {:else if s.signedIn}
        <Pill text="Signed in" tone="positive" />
      {:else}
        <Pill text="Not signed in" tone="warning" />
      {/if}
      <Dropdown title={s.everywhere ? "Every folder" : "Only chosen folders"} look="chip"
        help="Choose which folders get {s.name}. Pick the folders on the Folders & bots page."
        items={() => [
          action("Every folder", () => app.mcp(["everywhere", s.name, "on"], `${s.name} now goes to every folder.`), s.everywhere),
          action("Only chosen folders", () => app.mcp(["everywhere", s.name, "off"], `${s.name} now goes only to the folders you choose.`), !s.everywhere),
        ]} />
      {#if s.token}
        <!-- nothing to sign in to -->
      {:else if s.signedIn}
        <button class="btn-quiet" onclick={() => app.mcp(["logout", s.name], `Signed ${s.name} out.`)}>Sign out</button>
      {:else}
        <button class="btn-primary" onclick={() => app.mcpLogin(s.name)}>Sign in</button>
      {/if}
      <button class="btn-quiet" onclick={() => { renaming = s.name; newName = s.name; }}>Rename</button>
      <button class="btn-quiet" title="Add this server again with another account" onclick={() => another(s)}>{s.token ? "Another token" : "Another sign-in"}</button>
      <button class="btn-quiet tone-negative" onclick={() => app.mcp(["remove", s.name, "--forget"], `Removed ${s.name}.`)}>Remove</button>
    </div>
  {/each}

  {#if mcp?.local?.length}
    <div class="col" style="gap:8px;padding-top:6px">
      <span class="t-meta-strong c-muted">Set for one folder in your normal setup (other accounts don't get these)</span>
      {#each mcp.local as l (l.folder + "\n" + l.name)}
        <div class="panel row" style="padding:12px 16px;gap:12px;align-items:center">
          <div class="col" style="gap:2px;flex:1;min-width:0">
            <span class="t-body">{l.name} · {l.kind}</span>
            <span class="t-meta c-faint">{l.hint}.</span>
          </div>
          <button class="btn-quiet" onclick={() => (sharingLocal = l)}>{shareLocalLabel(l)}</button>
        </div>
      {/each}
    </div>
  {/if}

  {#if mcp?.candidates?.length}
    <div class="col" style="gap:8px;padding-top:6px">
      <span class="t-meta-strong c-muted">In your accounts' settings (set up per account or per folder today)</span>
      {#each mcp.candidates as c (c.id)}
        <div class="panel row" style="padding:12px 16px;gap:12px;align-items:center">
          <div class="col" style="gap:2px;flex:1;min-width:0">
            {#if moving === c.id}
              <!-- svelte-ignore a11y_autofocus -->
              <input class="field" style="max-width:240px" bind:value={moveName} autofocus placeholder="name for every account"
                onkeydown={(e) => { if (e.key === "Enter") void moveIn(c); if (e.key === "Escape") moving = undefined; }} />
            {:else}
              <span class="t-body">{c.name}{c.token ? " · token" : ""}</span>
            {/if}
            <span class="t-meta c-faint truncate">{c.address}</span>
            {#each c.places as p}
              <span class="t-meta c-faint truncate">{p}</span>
            {/each}
          </div>
          {#if moving === c.id}
            <button class="btn-primary" onclick={() => moveIn(c)}>Move in</button>
          {:else}
            <button class="btn-quiet" onclick={() => { moving = c.id; moveName = c.name; }}>Use for every account</button>
          {/if}
        </div>
      {/each}
    </div>
  {/if}

  {#if own}
    <div class="panel col" style="padding:16px;gap:6px">
      <span class="t-section">Spillover's own server</span>
      <span class="t-body">{own.installed}</span>
      <span class="t-body c-muted">{own.opsBot}</span>
      {#if own.command}
        <span class="t-meta c-faint">Set it up in a terminal: <code>{own.command}</code></span>
      {/if}
    </div>
  {/if}
</Page>

{#if sharingLocal}
  {@const l = sharingLocal}
  <Modal width={420} onclose={() => (sharingLocal = undefined)}>
    <div class="col" style="gap:6px">
      <span class="t-section">Give {l.name} to every account?</span>
      <span class="t-body c-muted">{l.confirm}</span>
    </div>
    <div class="row" style="gap:8px">
      <span class="spacer"></span>
      <button class="btn-quiet" onclick={() => (sharingLocal = undefined)}>Cancel</button>
      <button class="btn-primary" onclick={() => shareLocal(l)}>{l.signsInOnce ? "Move into Spillover" : "Make available everywhere"}</button>
    </div>
  </Modal>
{/if}
