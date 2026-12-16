<script lang="ts">
  // Setup's Connections: whether Spillover reaches Herdr and Orca, on one line each. Where it
  // looks shows only when that fails or is being changed. A Herdr chat can be moved into Orca from
  // here; folders and their accounts are in Folders & bots.
  import { onMount } from "svelte";
  import { app } from "../lib/app.svelte";
  import { CONNECTION_FIELDS, movableChats, reportSummary, reportTone, settingNote } from "../lib/connections";
  import type { ConnectionTool } from "../lib/types";
  import StatusDot from "../components/StatusDot.svelte";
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
</script>

<div class="col" style="gap:14px">
  {#each tools as { tool, name } (tool)}
    {@const report = app.connections[tool]}
    {@const busy = !!app.connectionBusy[tool]}
    <div class="col tool" style="gap:8px">
      <div class="row" style="gap:8px">
        <StatusDot tone={reportTone(report)} />
        <span class="t-body" title={report?.notFound ? report.reason : undefined}>{report ? reportSummary(report) : busy ? `Checking ${name}…` : name}</span>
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
      {:else if report && !report.reachable && !report.notFound}
        {#each report.settings as s (s.key)}
          <span class="t-meta c-faint">{s.label}: {settingNote(s)}</span>
        {/each}
      {/if}

      {#if report && movableChats(report).length}
        <details>
          <summary class="t-meta c-muted">Move a chat to Orca ({movableChats(report).length})</summary>
          {#each movableChats(report) as { space, chat } (chat.id)}
            <div class="row chat" style="gap:8px">
              <span class="t-meta">{chat.title}</span>
              <span class="t-meta c-faint">{[space, chat.tab, chat.state].filter(Boolean).join(" · ")}</span>
              <span class="spacer"></span>
              <button class="btn-quiet" disabled={!!app.movingChat}
                title={chat.movable ? "End it here and continue the same conversation in Orca" : "It is working or waiting: you will be asked first"}
                onclick={() => void app.moveToOrca(chat.id, chat.title)}>
                {app.movingChat === chat.id ? "Moving…" : "Move to Orca"}
              </button>
            </div>
          {/each}
        </details>
      {/if}
    </div>
  {/each}
</div>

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
  .chat { padding: 4px 0 0 14px; }
  summary { cursor: pointer; }
  .tone-negative { color: var(--negative); }
</style>
