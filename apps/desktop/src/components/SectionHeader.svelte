<script lang="ts">
  import type { Snippet } from "svelte";
  let { title, large = false, trailing }: { title: string; large?: boolean; trailing?: Snippet } = $props();
</script>

<div class="sh">
  <span class={large ? "t-section c-text" : "t-meta-strong c-muted"}>{title}</span>
  <span class="spacer"></span>
  {#if trailing}{@render trailing()}{/if}
</div>

<style>
  .sh { display: flex; align-items: baseline; gap: 8px; }
</style>
