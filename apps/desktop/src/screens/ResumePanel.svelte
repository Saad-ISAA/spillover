<script lang="ts">
  // Overview: whether resuming is working, and every chat stopped by a limit with when it resumes
  // (or what happened to it).
  import { app } from "../lib/app.svelte";
  import { fmt } from "../lib/fmt";
  import type { StoppedChat } from "../lib/types";
  import Pill from "../components/Pill.svelte";
  import Monogram from "../components/Monogram.svelte";
  import SectionHeader from "../components/SectionHeader.svelte";
  import ResumeStatePill from "./ResumeStatePill.svelte";

  const chats = $derived(app.state?.stoppedChats ?? []);
  /** Done more than a day ago: no longer news. */
  const isOld = (c: StoppedChat) => !!c.attemptedAt && app.now.getTime() - new Date(c.attemptedAt).getTime() > 86400_000;
  const order = (a: StoppedChat, b: StoppedChat) => {
    if (!a.attemptedAt && !b.attemptedAt) return (a.expected ? Date.parse(a.expected) : Infinity) - (b.expected ? Date.parse(b.expected) : Infinity);
    if (!a.attemptedAt) return -1;
    if (!b.attemptedAt) return 1;
    return Date.parse(b.attemptedAt) - Date.parse(a.attemptedAt);
  };
  const current = $derived(chats.filter((c) => !c.missed && !isOld(c)).sort(order));
  const leftAlone = $derived(chats.length - current.length);
  const linux = $derived(app.platform !== "macos");
  const footnote = $derived.by(() => {
    const parts: string[] = [];
    if (!app.state?.policy.resumeChats) parts.push("Turn on Resume chats automatically under Setup to continue chats stopped by a limit when their account has room.");
    else if (linux && !app.herdrOn && !app.orcaOn) parts.push("On Linux, chats resume by themselves in Herdr terminals and in Orca: turn on Herdr or Orca under Setup. Until then, use Continue under Sessions once a chat is due.");
    else if (linux) parts.push(`Chats in ${app.herdrOn && app.orcaOn ? "Herdr terminals and Orca" : app.herdrOn ? "Herdr terminals" : "Orca"} resume by themselves. Other chats get a Continue button under Sessions once they are due.`);
    if (leftAlone > 0) parts.push(`${fmt.plural(leftAlone, "older stopped chat")} left as ${leftAlone === 1 ? "it is" : "they are"}.`);
    return parts.join(" ");
  });
</script>

<div class="panel">
  <SectionHeader title="Auto resume" large>
    {#snippet trailing()}
      <div class="row" style="gap:10px">
        {#if !app.resumesAutomatically}<Pill text="Off" />{:else}<Pill text="On" tone="positive" />{/if}
        <button class="btn-link" onclick={() => (app.section = "sessions")}>Sessions</button>
      </div>
    {/snippet}
  </SectionHeader>
  {#if current.length === 0}
    <span class="t-body c-muted">No chat is waiting on a usage limit. When one stops, it shows here with when it will resume.</span>
  {:else}
    <div class="col">
      {#each current as chat, i (chat.conversationId)}
        <div class="line">
          <div class="col" style="flex:1;gap:1px;min-width:0">
            <span class="t-body truncate">{chat.title ?? "Untitled chat"}</span>
            <span class="t-meta c-faint truncate">{fmt.folderName(chat.cwd)} · {chat.pausedAtCap ? "paused at the cap" : "stopped"} {fmt.moment(new Date(chat.stoppedAt), app.now)}</span>
          </div>
          {#if chat.targetProfileId && app.account(chat.targetProfileId)}
            <div class="row" style="gap:6px;width:140px">
              <Monogram id={chat.targetProfileId} size={16} />
              <span class="t-meta c-muted truncate">{app.account(chat.targetProfileId)?.name}</span>
            </div>
          {/if}
          <div class="row" style="width:150px;justify-content:flex-end"><ResumeStatePill {chat} /></div>
        </div>
        {#if i < current.length - 1}<div class="rule"></div>{/if}
      {/each}
    </div>
  {/if}
  {#if footnote}<span class="t-meta c-faint">{footnote}</span>{/if}
</div>

<style>
  .line { display: flex; align-items: center; gap: 10px; padding: 8px 0; }
</style>
