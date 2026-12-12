<script lang="ts">
  // A chart on a panel: a title, an optional trailing control or link, the chart, a muted footnote.
  import type { Snippet } from "svelte";

  let { title, trailing, footnote, children, grow = false }:
    { title: string; trailing?: Snippet; footnote?: string; children: Snippet; grow?: boolean } = $props();
</script>

<section class="panel card" class:grow>
  <div class="head">
    <span class="t-section">{title}</span>
    <span class="spacer"></span>
    {#if trailing}{@render trailing()}{/if}
  </div>
  {@render children()}
  {#if footnote}<span class="t-meta c-faint">{footnote}</span>{/if}
</section>

<style>
  .card { padding: 18px 20px; gap: 12px; }
  .grow { flex: 1; }
  .head { display: flex; align-items: center; gap: 8px; min-height: 26px; }
</style>
