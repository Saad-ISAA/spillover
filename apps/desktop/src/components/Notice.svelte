<script lang="ts">
  // A line of explanation that carries a status: a coloured icon, the words in ink, one action.
  import type { Snippet } from "svelte";
  import type { Tone } from "../lib/types";
  import { toneVar, washVar } from "../lib/fmt";
  import Icon from "./Icon.svelte";

  let { icon, tone, text, action }: { icon: any; tone: Tone; text: string; action?: Snippet } = $props();
</script>

<div class="notice" style="background:{washVar(tone)}">
  <span class="icon"><Icon name={icon} size={13} stroke={2.4} color={toneVar(tone)} /></span>
  <span class="text selectable">{text}</span>
  {#if action}<span class="action">{@render action()}</span>{/if}
</div>

<style>
  .notice { display: flex; align-items: flex-start; gap: 8px; padding: 8px 10px; border-radius: 8px; }
  .icon { flex: none; padding-top: 2px; display: flex; }
  .text { flex: 1; color: var(--text); font-size: var(--t-body); line-height: 1.4; }
  .action { flex: none; padding-top: 2px; }
</style>
