<script lang="ts">
  // One horizontal 100% bar split by series with a 2px surface gap, and a legend with each share.
  import { fmt } from "../lib/fmt";

  let { parts, format = fmt.tokens }:
    { parts: { id: string; label: string; color: string; value: number; hatch?: boolean }[]; format?: (n: number) => string } = $props();
  const total = $derived(parts.reduce((s, p) => s + Math.max(0, p.value), 0));
  const shown = $derived(parts.filter((p) => p.value > 0));
  const pct = (v: number) => (total ? Math.round((v / total) * 100) : 0);
  const fill = (p: { color: string; hatch?: boolean }) =>
    p.hatch ? `repeating-linear-gradient(135deg, ${p.color} 0 2px, color-mix(in srgb, ${p.color} 45%, var(--sheet)) 2px 3.5px)` : p.color;
</script>

<div class="share">
  <div class="bar" role="img" aria-label={shown.map((p) => `${p.label} ${pct(p.value)}%`).join(", ")}>
    {#each shown as p (p.id)}
      <div class="seg" style="flex:{p.value} 1 0;background:{fill(p)}" title="{p.label}: {format(p.value)}"></div>
    {:else}
      <div class="seg" style="flex:1;background:var(--track)"></div>
    {/each}
  </div>
  <div class="legend">
    {#each shown as p (p.id)}
      <div class="key">
        <span class="sw" style="background:{fill(p)}"></span>
        <span class="name truncate">{p.label}</span>
        <span class="spacer"></span>
        <span class="v fig">{pct(p.value)}%</span>
      </div>
    {/each}
  </div>
</div>

<style>
  .share { display: flex; flex-direction: column; gap: 10px; }
  .bar { display: flex; gap: 2px; height: 10px; border-radius: 4px; overflow: hidden; }
  .seg { min-width: 3px; }
  .legend { display: flex; flex-direction: column; gap: 6px; }
  .key { display: flex; align-items: center; gap: 7px; font-size: var(--t-body); min-width: 0; }
  .sw { width: 9px; height: 9px; border-radius: 2px; flex: none; }
  .name { color: var(--text); }
  .v { font-weight: 600; color: var(--text); }
</style>
