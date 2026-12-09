<script lang="ts">
  // Tokens per day from the local session logs; today in the data hue, earlier days in grey.
  import type { UsageSummary } from "../lib/types";
  import { fmt, localDay } from "../lib/fmt";
  import { niceTicks } from "../lib/chart";

  let { summary, height = 160 }: { summary: UsageSummary; height?: number } = $props();
  let width = $state(400);
  const axisW = 40, axisH = 16, top = 6;
  const plotW = $derived(Math.max(10, width - axisW));
  const plotH = $derived(height - axisH - top);
  const days = $derived(summary.byDay);
  const ticks = $derived(niceTicks(Math.max(1, ...days.map((d) => d.tokens)), 4));
  const max = $derived(ticks[ticks.length - 1] || 1);
  const slot = $derived(plotW / Math.max(1, days.length));
  const stride = $derived(days.length > 14 ? 5 : days.length > 7 ? 2 : 1);
  const y = (v: number) => top + plotH - (v / max) * plotH;
  function label(iso: string) {
    const d = localDay(iso);
    return days.length > 7
      ? new Intl.DateTimeFormat(undefined, { day: "numeric", month: "short" }).format(d)
      : new Intl.DateTimeFormat(undefined, { weekday: "short" }).format(d);
  }
</script>

<div class="chart" bind:clientWidth={width} style="height:{height}px" role="img"
  aria-label="Tokens per day for the last {days.length} days. Today: {fmt.tokens(days[days.length - 1]?.tokens ?? 0)}.">
  <svg {width} {height}>
    {#each ticks as v}
      <line x1="0" x2={plotW} y1={y(v)} y2={y(v)} stroke="var(--rule)" />
      <text x={plotW + 6} y={y(v) + 3} class="axis">{fmt.tokens(v)}</text>
    {/each}
    {#each days as d, i}
      {@const h = (d.tokens / max) * plotH}
      <rect x={i * slot + slot * 0.19} y={top + plotH - h} width={slot * 0.62} height={h}
        fill={i === days.length - 1 ? "var(--data)" : "var(--faint)"} fill-opacity={i === days.length - 1 ? 1 : 0.45} />
      {#if (days.length - 1 - i) % stride === 0}
        <text x={i * slot + slot / 2} y={height - 3} class="axis" text-anchor="middle">{label(d.date)}</text>
      {/if}
    {/each}
  </svg>
</div>

<style>
  .chart { width: 100%; }
  svg { display: block; overflow: visible; }
  .axis { font-size: 9px; fill: var(--faint); font-family: var(--font-text); }
</style>
