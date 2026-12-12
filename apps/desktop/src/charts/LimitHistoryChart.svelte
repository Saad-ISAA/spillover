<script lang="ts">
  // One window's recorded readings over the last week (resets show as drops to zero), with a
  // crosshair and a tooltip, and the 80% warning as a dashed reference line.
  import type { UsagePoint, WindowKind } from "../lib/types";
  import { dayStarts } from "../lib/chart";
  import { WARNING_THRESHOLD } from "../lib/fmt";

  let { points, kind, now, height = 150 }: { points: UsagePoint[]; kind: WindowKind; now: Date; height?: number } = $props();
  let width = $state(400);
  let hover = $state<number | undefined>(undefined);
  const axisW = 40, axisH = 16, top = 8;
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
      if (at < from) continue;
      const r = p[rk as "fiveHourResetsAt"];
      // A reading taken after its window reset counts as an empty window.
      out.push([at, r && at >= new Date(r).getTime() ? 0 : v]);
    }
    return out;
  });
  const path = $derived(samples.map(([t, v], i) => `${i ? "L" : "M"}${x(t)},${y(v)}`).join(""));

  function move(e: MouseEvent) {
    const r = (e.currentTarget as SVGElement).getBoundingClientRect();
    const px = e.clientX - r.left;
    let best: number | undefined, dist = Infinity;
    samples.forEach(([t], i) => { const d = Math.abs(x(t) - px); if (d < dist) { dist = d; best = i; } });
    hover = best;
  }
  const when = (t: number) => new Intl.DateTimeFormat(undefined, { weekday: "short", hour: "2-digit", minute: "2-digit" }).format(new Date(t));
  const hx = $derived(hover === undefined ? 0 : x(samples[hover][0]));
</script>

{#if samples.length < 2}
  <div class="empty t-meta c-muted" style="min-height:{height}px">History builds up as you use this account. Each Claude reply adds a reading.</div>
{:else}
  <div class="chart" bind:clientWidth={width} style="height:{height}px">
    <svg {width} {height} role="img" aria-label="Limit readings over the last 7 days" onmousemove={move} onmouseleave={() => (hover = undefined)}>
      {#each [0, 25, 50, 75, 100] as v}
        <line x1="0" x2={plotW} y1={y(v)} y2={y(v)} stroke="var(--rule)" />
        <text x={plotW + 8} y={y(v) + 3} class="axis">{v}%</text>
      {/each}
      {#each dayStarts(new Date(from), now) as d}
        <text x={x(d.getTime())} y={height - 3} class="axis" text-anchor="middle">{new Intl.DateTimeFormat(undefined, { weekday: "short" }).format(d)}</text>
      {/each}
      <line x1="0" x2={plotW} y1={y(WARNING_THRESHOLD)} y2={y(WARNING_THRESHOLD)} stroke="var(--muted)" stroke-width="1.5" stroke-dasharray="6 4" opacity="0.7" />
      <text x="4" y={y(WARNING_THRESHOLD) - 4} class="axis ref">Warns at {WARNING_THRESHOLD}%</text>
      <defs><clipPath id="plot-{kind}"><rect x="0" y="0" width={plotW} height={height} /></clipPath></defs>
      <g clip-path="url(#plot-{kind})">
        <path d={path} fill="none" stroke="var(--data)" stroke-width="2" stroke-linejoin="round" stroke-linecap="round" />
      </g>
      {#if hover !== undefined}
        <line x1={hx} x2={hx} y1={top} y2={top + plotH} stroke="var(--muted)" stroke-width="1" opacity="0.6" />
        <circle cx={hx} cy={y(samples[hover][1])} r="4" fill="var(--data)" stroke="var(--sheet)" stroke-width="2" />
      {/if}
      <rect x="0" y="0" width={plotW} height={height} fill="transparent" />
    </svg>
    {#if hover !== undefined}
      <div class="tip" style="left:{hx}px;transform:translateX({hx > plotW * 0.6 ? 'calc(-100% - 12px)' : '12px'})">
        <span class="tip-val fig">{Math.round(samples[hover][1])}%</span>
        <span class="tip-day">{when(samples[hover][0])}</span>
      </div>
    {/if}
  </div>
{/if}

<style>
  .chart { width: 100%; position: relative; }
  svg { display: block; overflow: visible; }
  .axis { font-size: 9px; fill: var(--faint); font-family: var(--font-text); }
  .axis.ref { fill: var(--muted); }
  .empty { display: flex; align-items: center; justify-content: center; text-align: center; }
  .tip {
    position: absolute; top: 4px; pointer-events: none; z-index: 2;
    background: var(--sheet); border: 1px solid var(--border); border-radius: 8px; padding: 6px 9px;
    box-shadow: 0 4px 14px rgba(0, 0, 0, 0.08); display: flex; flex-direction: column; gap: 1px; white-space: nowrap;
  }
  .tip-val { font-size: 13px; font-weight: 600; color: var(--text); }
  .tip-day { font-size: var(--t-meta); color: var(--muted); }
</style>
