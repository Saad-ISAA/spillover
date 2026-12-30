<script lang="ts">
  // What Spillover will do, or did, about one stopped chat.
  import { app } from "../lib/app.svelte";
  import { fmt } from "../lib/fmt";
  import type { StoppedChat } from "../lib/types";
  import Pill from "../components/Pill.svelte";

  let { chat }: { chat: StoppedChat } = $props();
  const resumes = $derived(app.state?.policy.resumeChats === true && app.platform === "macos");
  const when = $derived(chat.attemptedAt ? " " + fmt.moment(new Date(chat.attemptedAt), app.now) : "");
  const expected = $derived(chat.expected ? new Date(chat.expected) : undefined);
</script>

{#if chat.retrying && chat.outcome}
  <Pill text="Retrying ({chat.tries ?? 1} of 3)" tone="warning" title="The last try failed: {chat.outcome} Spillover tries again in two minutes." />
{:else if chat.outcome}
  {#if chat.outcome === "resumed"}
    <Pill text="Resumed{when}" tone="positive" />
  {:else}
    <Pill text="Not resumed" tone="negative" title={chat.outcome} />
  {/if}
{:else if !chat.targetProfileId}
  <Pill text="Folder refused" tone="negative" title={chat.problem} />
{:else if chat.missed}
  <Pill text="Left as it is" title="Its account has had room for more than 3 hours, so it was not resumed. Send it a message to continue." />
{:else if !resumes}
  <Pill text={expected ? (expected <= app.now ? "Can continue" : `Room ${fmt.moment(expected, app.now)}`) : "Waiting for room"} title="Resuming chats is off: send it a message to continue." />
{:else if expected}
  <Pill text={expected <= app.now ? "Resuming…" : `Resumes ${fmt.moment(expected, app.now)}`} tone="data" title="A minute after its account has room again." />
{:else}
  <Pill text="Waiting for room" title="Resumes a minute after its account has room again." />
{/if}
