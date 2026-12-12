<script lang="ts">
  // A tiny single-series line with no axes; optional area wash under it.
  import { monotonePath } from "../lib/chart";

  let { values, color = "var(--data)", area = true, height = 22, label = "" }:
    { values: number[]; color?: string; area?: boolean; height?: number; label?: string } = $props();
  let width = $state(120);
  const pad = 2;
  const pts = $derived.by(() => {
    const max = Math.max(1, ...values);
    const n = values.length;
    return values.map((v, i) => ({ x: n <= 1 ? width / 2 : (i / (n - 1)) * width, y: pad + (height - 2 * pad) * (1 - v / max) }));
  });
  const line = $derived(monotonePath(pts));
  const fill = $derived(pts.length > 1 ? `${line}L${pts[pts.length - 1].x},${height}L${pts[0].x},${height}Z` : "");
</script>

<div class="spark" bind:clientWidth={width} style="height:{height}px" role="img" aria-label={label}>
  {#if values.length > 1}
    <svg {width} {height}>
      {#if area}<path d={fill} fill={color} fill-opacity="0.12" />{/if}
      <path d={line} fill="none" stroke={color} stroke-width="1.5" stroke-linejoin="round" stroke-linecap="round" />
      <circle cx={pts[pts.length - 1].x} cy={pts[pts.length - 1].y} r="2" fill={color} />
    </svg>
  {/if}
</div>

<style>
  .spark { width: 100%; }
  svg { display: block; overflow: visible; }
</style>
