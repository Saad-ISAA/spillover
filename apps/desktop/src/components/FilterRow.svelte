<script lang="ts">
  // One row above the charts: the scope on the left, the range on the right.
  import type { Snippet } from "svelte";
  let { scope, range }: { scope?: Snippet; range?: Snippet } = $props();
</script>

<div class="filters">
  <div class="scope">{#if scope}{@render scope()}{/if}</div>
  {#if range}{@render range()}{/if}
</div>

<style>
  .filters { display: flex; align-items: center; gap: 16px; min-height: 28px; }
  .scope { flex: 1; min-width: 0; display: flex; align-items: center; gap: 4px; flex-wrap: wrap; }
</style>
