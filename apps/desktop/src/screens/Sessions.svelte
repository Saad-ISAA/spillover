<script lang="ts">
  import { onMount } from "svelte";
  import { app } from "../lib/app.svelte";
  import { fmt } from "../lib/fmt";
  import type { Session } from "../lib/types";
  import Page from "../components/Page.svelte";
  import Monogram from "../components/Monogram.svelte";
  import Pill from "../components/Pill.svelte";
  import Notice from "../components/Notice.svelte";
  import AppIcon from "../components/AppIcon.svelte";
  import ResumeStatePill from "./ResumeStatePill.svelte";

  const sessions = $derived(app.state?.sessions ?? []);
  const stale = $derived(app.staleSessions.length);
  const stopped = $derived(app.state?.stoppedChats ?? []);
  const machine = $derived(app.platform === "linux" ? "this computer" : "this Mac");
  onMount(() => void app.refreshState());
</script>

<Page title="Sessions" subtitle="{fmt.plural(sessions.length, 'Claude session')} running on {machine}, and the account each one is using.">
  {#snippet actions()}<button class="btn-quiet" onclick={() => app.refreshState()}>Refresh</button>{/snippet}

  {#if stale > 0}
    <Notice icon="cycle" tone="warning" text="{fmt.plural(stale, 'session')} {stale === 1 ? 'is' : 'are'} still on an old account. Their folder now uses another account. Restart them to switch: reload the editor window, and its chats continue on the new account with their history." />
  {/if}

  <div class="by-account">
    {#each app.accounts as a, i (a.id)}
      {#if i > 0}<div class="vr"></div>{/if}
      <div class="row cell" style="gap:10px">
        <Monogram id={a.id} size={22} />
        <div class="col" style="min-width:0">
          <span class="t-meta c-muted truncate">{a.name}</span>
          <span class="fig" style="font-size:22px;font-weight:600;line-height:1.15">{a.running}</span>
        </div>
      </div>
    {/each}
  </div>

  {#if stopped.length}
    <div class="col">
      <span class="t-strong" style="padding-bottom:8px">Stopped by a limit or a cap</span>
      <div class="rule"></div>
      {#each stopped as chat (chat.conversationId)}
        <div class="srow">
          <div class="col" style="flex:1;gap:1px;min-width:0">
            <span class="t-body truncate">{chat.title ?? "Untitled chat"}</span>
            <span class="t-meta c-faint truncate">{fmt.folderName(chat.cwd)}</span>
          </div>
          <span class="t-body c-muted truncate" style="width:150px">{app.account(chat.targetProfileId)?.name ?? "–"}</span>
          <span class="t-meta c-muted tnum" style="width:110px;text-align:right">{chat.pausedAtCap ? "paused" : "stopped"} {fmt.moment(new Date(chat.stoppedAt), app.now)}</span>
          <div class="row" style="width:170px;justify-content:flex-end">
            {#if app.platform !== "macos" && app.dueChats[chat.conversationId] && chat.targetProfileId}
              <button class="btn-quiet tone-positive" title="Its account has room again. Gets the chat onto {app.account(chat.targetProfileId)?.name ?? chat.targetProfileId}; then send it a message to continue." onclick={() => app.prepareResume(chat.conversationId)}>Continue</button>
            {:else}
              <ResumeStatePill {chat} />
            {/if}
          </div>
        </div>
        <div class="rule"></div>
      {/each}
      <span class="t-meta c-faint" style="padding-top:8px">{app.platform === "macos" && app.state?.policy.resumeChats
            ? "Spillover sends each chat a resume message in its own panel a minute after its account has room again."
            : app.resumesAutomatically
              ? "Chats in Herdr terminals are resumed there a minute after their account has room again. For other chats, Continue gets them onto that account; then send a message."
              : "Once a stopped chat's account has room again, Continue gets it onto that account; then send it a message to continue."}</span>
    </div>
  {/if}

  <div class="col">
    <div class="srow head t-meta c-muted">
      <span style="flex:1">Folder</span>
      <span style="width:150px">Account</span>
      <span style="width:90px;text-align:right">Started</span>
      <span style="width:170px;text-align:right">State</span>
    </div>
    <div class="rule"></div>
    {#if !sessions.length}<div class="none t-body c-muted">No Claude sessions running.</div>{/if}
    {#each sessions as s (s.pid)}
      {@render row(s)}
      <div class="rule"></div>
    {/each}
  </div>

  <span class="t-meta c-faint">Spillover reads only each Claude process's folder, its CLAUDE_CONFIG_DIR / SPILLOVER_PROFILE variables and the conversation id in its arguments. Nothing else from the process is read or stored.</span>
</Page>

{#snippet row(s: Session)}
  {@const a = app.account(s.actualProfileId)}
  <div class="srow">
    <AppIcon editor={s.editor} size={18} />
    <div class="col" style="flex:1;gap:1px;min-width:0">
      <span class="t-body truncate">{s.cwd ? fmt.folderName(s.cwd) : "Unknown folder"}</span>
      <span class="mono c-faint">pid {s.pid}</span>
    </div>
    <div class="row" style="width:150px;gap:6px">
      {#if a}<Monogram id={a.id} size={18} />{/if}
      <span class="t-body truncate" style="color:{a ? 'var(--text)' : 'var(--muted)'}">{a?.name ?? "Unknown account"}</span>
    </div>
    <span class="t-meta c-muted tnum" style="width:90px;text-align:right">{s.startedAt ? fmt.relative(new Date(s.startedAt), app.now) : "–"}</span>
    <div class="row" style="width:170px;justify-content:flex-end">
      {#if s.conversationId && app.waitingChats[s.conversationId]}
        {@const waiting = app.waitingChats[s.conversationId]}
        {#if waiting.resumesWork}
          <button class="btn-quiet tone-warning" title="Claude is waiting for your answer in this chat's terminal. Open the chat and answer Claude's question, then press Continue: it is told to resume the work the move stopped." onclick={() => app.continueWaiting(s.conversationId!)}>Continue</button>
        {:else}
          <Pill text="Answer Claude in the chat" tone="warning" title="Claude is waiting for your answer in this chat's terminal. Open the chat and answer Claude's question; it then continues with your next message." />
        {/if}
      {:else if s.state === "matches"}
        <Pill text="As assigned" tone="positive" />
      {:else if s.state === "stale"}
        {@const name = app.account(s.expected)?.name ?? s.expected}
        {#if s.pid in app.moving}
          <Pill text="Moving after this reply" tone="data" />
        {:else if s.editor && s.conversationId}
          <button class="btn-quiet tone-warning" title="Waits for the current reply and any background tasks to finish, then this chat continues on {name} with its history." onclick={() => app.restartOnAssignedAccount(s.pid)}>Move to {name}</button>
        {:else if s.herdrTerminal && s.conversationId && app.herdrOn}
          <button class="btn-quiet tone-warning" title="Waits for the current reply, then starts this chat again in its Herdr terminal on {name}, with its history." onclick={() => app.restartOnAssignedAccount(s.pid)}>Move to {name}</button>
        {:else if s.orca === "chat" && s.conversationId && app.orcaOn}
          <button class="btn-quiet tone-warning" title="Waits for the current reply, then ends this Orca chat's process: Orca starts it again on {name}, with its history, on its next message." onclick={() => app.restartOnAssignedAccount(s.pid)}>Move to {name}</button>
        {:else}
          <Pill text="Restart for {name}" tone="warning" title="A terminal chat: start it again (claude -r) to switch." />
        {/if}
      {:else if s.state === "refusedNow"}
        <Pill text="Folder now refused" tone="negative" />
      {:else if s.state === "unknownAccount"}
        <Pill text="Not a Spillover account" title="Started with a CLAUDE_CONFIG_DIR that is not one of your accounts. Add it under Accounts → Existing config folder." />
      {:else}
        <Pill text="Background helper" title="A short run by a plugin or tool in a temporary folder. It uses the account of the chat that started it." />
      {/if}
    </div>
  </div>
{/snippet}

<style>
  .by-account { display: flex; height: 64px; background: var(--sheet); border: 1px solid var(--border); border-radius: 10px; }
  .cell { flex: 1; padding: 0 16px; min-width: 0; }
  .vr { width: 1px; background: var(--border); }
  .srow { display: flex; align-items: center; gap: 8px; padding: 10px 0; }
  .srow.head { padding: 0 0 8px; }
  .none { min-height: 60px; display: flex; align-items: center; justify-content: center; }
</style>
