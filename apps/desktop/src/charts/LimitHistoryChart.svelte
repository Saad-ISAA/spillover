<script lang="ts">
  // One window's recorded readings over the last week (resets show as drops to zero).
  import type { UsagePoint, WindowKind } from "../lib/types";
  import { dayStarts } from "../lib/chart";

  let { points, kind, now, height = 150 }: { points: UsagePoint[]; kind: WindowKind; now: Date; height?: number } = $props();
  let width = $state(400);
  const axisW = 34, axisH = 16, top = 6;
  const plotW = $derived(Math.max(10, width - axisW));
  const plotH = $derived(height - axisH - top);
  const from = $derived(now.getTime() - 7 * 86400_000);
  const x = (t: number) => ((t - from) / (now.getTime() - from)) * plotW;
  const y = (v: number) => top + plotH - (v / 105) * plotH;

  const samples = $derived.by(() => {
    const key = kind === "five_hour" ? "fiveHour" : "sevenDay";
    const rk = kind === "five_hour" ? "fiveHourResetsAt" : "sevenDayResetsAt";
    const out: [number, number][] = [];
    for (const p of points) {
      const v = p[key as "fiveHour"];
      if (v === undefined) continue;
      const at = new Date(p.at).getTime();
      const r = p[rk as "fiveHourResetsAt"];
      // A reading taken after its window reset counts as an empty window.
      out.push([at, r && at >= new Date(r).getTime() ? 0 : v]);
    }
    return out;
  });
  const path = $derived(samples.map(([t, v], i) => `${i ? "L" : "M"}${x(t)},${y(v)}`).join(""));
</script>

{#if samples.length < 2}
  <div class="empty t-meta c-muted" style="min-height:{height}px">History builds up as you use this account. Each Claude reply adds a reading.</div>
{:else}
  <div class="chart" bind:clientWidth={width} style="height:{height}px">
    <svg {width} {height}>
      {#each [0, 25, 50, 75, 100] as v}
        <line x1="0" x2={plotW} y1={y(v)} y2={y(v)} stroke="var(--rule)" />
        <text x={plotW + 6} y={y(v) + 3} class="axis">{v}%</text>
      {/each}
      {#each dayStarts(new Date(from), now) as d}
        <text x={x(d.getTime())} y={height - 3} class="axis" text-anchor="middle">{new Intl.DateTimeFormat(undefined, { weekday: "short" }).format(d)}</text>
      {/each}
      <defs><clipPath id="plot-{kind}"><rect x="0" y="0" width={plotW} height={height} /></clipPath></defs>
      <g clip-path="url(#plot-{kind})">
        <path d={path} fill="none" stroke="var(--data)" stroke-width="2" stroke-linejoin="round" />
      </g>
      <line x1="0" x2={plotW} y1={y(80)} y2={y(80)} stroke="var(--warning)" stroke-opacity="0.5" stroke-dasharray="3 3" />
    </svg>
  </div>
{/if}

<style>
  .chart { width: 100%; }
  svg { display: block; overflow: visible; }
  .axis { font-size: 9px; fill: var(--faint); font-family: var(--font-text); }
  .empty { display: flex; align-items: center; justify-content: center; text-align: center; }
</style>
