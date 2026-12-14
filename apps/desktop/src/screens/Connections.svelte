<script lang="ts">
  // Setup's Connections: what Spillover uses to reach Herdr and Orca (found by itself, or chosen
  // here), a read-only check of each, and what each holds: Herdr's spaces and the chats in their
  // tabs, Orca's workspaces, chats and bots, each folder with the account it routes to. A Herdr
  // chat can be moved into Orca from here.
  import { onMount } from "svelte";
  import { app } from "../lib/app.svelte";
  import { fmt } from "../lib/fmt";
  import { CONNECTION_FIELDS, chatsByTab, reportSummary, settingNote } from "../lib/connections";
  import type { ConnectionAccount, ConnectionSpace, ConnectionTool } from "../lib/types";
  import StatusDot from "../components/StatusDot.svelte";
  import Dropdown, { action, divider, note, type DropdownItem } from "../components/Dropdown.svelte";
  import Modal from "../components/Modal.svelte";

  const tools: { tool: ConnectionTool; name: string }[] = [
    { tool: "herdr", name: "Herdr" },
    { tool: "orca", name: "Orca" },
  ];

  /** Values typed into the fields, per tool; only changed ones are saved. */
  let edits = $state<Record<ConnectionTool, Record<string, string>>>({ herdr: {}, orca: {} });
  let editing = $state<Partial<Record<ConnectionTool, boolean>>>({});

  // A check runs a few read-only commands, so it runs when Setup opens, not on every refresh.
  onMount(() => {
    void app.checkConnection("herdr");
    void app.checkConnection("orca");
  });

  async function save(tool: ConnectionTool) {
    await app.checkConnection(tool, { ...edits[tool] });
    if (!app.connectionError[tool]) {
      edits[tool] = {};
      editing[tool] = false;
    }
  }

  function routeItems(folder: string, tool: ConnectionTool): DropdownItem[] {
    const accounts = app.accounts.filter((a) => !a.isDefault);
    if (!accounts.length) return [note("Add an account first")];
    const pick = async (id: string) => { await app.assign(folder, id); await app.checkConnection(tool); };
    const items: DropdownItem[] = [note(`New chats in ${fmt.folderName(folder)} use…`)];
    for (const a of accounts) items.push(action(a.name, () => void pick(a.id)));
    items.push(divider, action("Auto (most room)", () => void pick("auto")));
    return items;
  }

  function accountText(a?: ConnectionAccount): string {
    if (!a) return "";
    return a.source === "mainRepository" ? `${a.name} (through its main repository)` : a.name;
  }
</script>

<div class="col" style="gap:14px">
  {#each tools as { tool, name } (tool)}
    {@const report = app.connections[tool]}
    {@const busy = !!app.connectionBusy[tool]}
    <div class="col tool" style="gap:8px">
      <div class="row" style="gap:8px">
        <StatusDot tone={!report ? "neutral" : report.reachable ? "positive" : "negative"} />
        <span class="t-body">{report ? reportSummary(report) : busy ? `Checking ${name}…` : name}</span>
        <span class="spacer"></span>
        <button class="btn-quiet" disabled={busy} onclick={() => void app.checkConnection(tool)}>{busy ? "Checking…" : "Check"}</button>
        <button class="btn-quiet" onclick={() => (editing[tool] = !editing[tool])}>{editing[tool] ? "Close" : "Change…"}</button>
      </div>
      {#if app.connectionError[tool]}
        <span class="t-meta tone-negative">{app.connectionError[tool]}</span>
      {/if}

      {#if editing[tool]}
        <div class="col" style="gap:6px">
          {#each CONNECTION_FIELDS[tool] as field (field.key)}
            {@const setting = report?.settings.find((s) => s.key === field.key)}
            <label class="col" style="gap:2px">
              <span class="t-meta c-muted">{field.label}</span>
              <input class="field" placeholder={setting?.value ?? field.placeholder}
                value={edits[tool][field.key] ?? (setting?.source === "chosen" ? setting.value ?? "" : "")}
                oninput={(e) => (edits[tool][field.key] = (e.currentTarget as HTMLInputElement).value)} />
            </label>
          {/each}
          <div class="row" style="gap:8px">
            <span class="t-meta c-faint">Leave a field empty to let Spillover find it.</span>
            <span class="spacer"></span>
            <button class="btn-quiet" disabled={busy} onclick={() => void save(tool)}>Save and check</button>
          </div>
        </div>
      {:else if report}
        {#each report.settings as s (s.key)}
          <span class="t-meta c-faint">{s.label}: {settingNote(s)}</span>
        {/each}
      {/if}

      {#if report?.reachable}
        {#each report.spaces as space (space.id)}
          {@render spaceRow(space, tool)}
        {/each}
        {#if report.bots.length}
          <span class="t-meta c-muted">Bots</span>
          {#each report.bots as bot (bot.id)}
            <span class="t-meta c-faint">{bot.name} · {bot.agent}{bot.paused ? " · paused" : ""} · {fmt.plural(bot.chats, "chat")}{bot.purpose ? ` · ${bot.purpose}` : ""}</span>
          {/each}
        {/if}
      {/if}
    </div>
  {/each}
</div>

{#snippet spaceRow(space: ConnectionSpace, tool: ConnectionTool)}
  <div class="col space" style="gap:4px">
    <div class="row" style="gap:8px">
      <span class="t-body">{space.name}</span>
      {#if space.folder}<span class="t-meta c-faint">{space.folder}</span>{/if}
      <span class="spacer"></span>
      {#if space.folder}
        <Dropdown look="link" title={accountText(space.account) || "Choose an account"} help="The account new chats in this folder use"
          items={() => routeItems(space.folder!, tool)} />
      {/if}
    </div>
    {#each chatsByTab(space) as group (group.tab)}
      {#if tool === "herdr" && group.tab}<span class="t-meta c-muted">{group.tab}</span>{/if}
      {#each group.chats as chat, i (chat.id + i)}
        <div class="row chat" style="gap:8px">
          <span class="t-meta">{chat.title}</span>
          <span class="t-meta c-faint">{chat.kind}{chat.state ? ` · ${chat.state}` : ""}</span>
          {#if chat.account && chat.folder !== space.folder}
            <span class="t-meta c-faint">→ {accountText(chat.account)}</span>
          {/if}
          <span class="spacer"></span>
          {#if tool === "herdr" && chat.kind === "claude"}
            <button class="btn-quiet" disabled={!!app.movingChat || !chat.folder}
              title={chat.movable ? "End it here and continue the same conversation in Orca" : "It is working or waiting: you will be asked first"}
              onclick={() => void app.moveToOrca(chat.id, chat.title)}>
              {app.movingChat === chat.id ? "Moving…" : "Move to Orca"}
            </button>
          {/if}
        </div>
      {/each}
    {/each}
  </div>
{/snippet}

{#if app.moveNeedsForce}
  {@const ask = app.moveNeedsForce}
  <Modal width={400} onclose={() => (app.moveNeedsForce = undefined)}>
    <div class="col" style="gap:6px">
      <span class="t-section">Move "{ask.title}" while it works or waits?</span>
      <span class="t-body c-muted">{ask.message}</span>
      <span class="t-body c-muted">Its turn is cut off in Herdr; in Orca it is told to continue where it left off.</span>
    </div>
    <div class="row" style="gap:8px">
      <span class="spacer"></span>
      <button class="btn-quiet" onclick={() => (app.moveNeedsForce = undefined)}>Wait</button>
      <button class="btn-quiet tone-negative" onclick={() => void app.moveToOrca(ask.terminal, ask.title, true)}>Move now</button>
    </div>
  </Modal>
{/if}

<style>
  .tool { padding-bottom: 6px; }
  .space { padding: 6px 0 2px 14px; border-left: 1px solid var(--rule, rgba(127, 127, 127, 0.2)); }
  .chat { padding-left: 10px; }
  .tone-negative { color: var(--negative); }
</style>
