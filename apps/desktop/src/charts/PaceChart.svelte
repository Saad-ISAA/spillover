<script lang="ts">
  // The signature chart: one limit window from its start to its reset. The solid line is what was
  // used (as recorded), the dotted diagonal is an even pace, and the dashed line is where the
  // current pace leads: to the limit before the reset, or to the projected use at the reset.
  import type { UsagePoint, UsageWindow } from "../lib/types";
  import { fmt, loadTone, outlookSentence } from "../lib/fmt";
  import { dayStarts, hourStarts, monotonePath } from "../lib/chart";

  let { window: w, points, now, height = 120, compact = false }: {
    window: UsageWindow; points: UsagePoint[]; now: Date; height?: number; compact?: boolean;
  } = $props();

  let width = $state(400);
  const f = $derived(w.forecast);
  const axisW = 34, axisH = 16, top = 16;
  const plotW = $derived(Math.max(10, width - axisW));
  const plotH = $derived(Math.max(10, height - axisH - top));

  const start = $derived(f ? new Date(f.windowStart).getTime() : 0);
  const end = $derived(f ? new Date(f.resetsAt).getTime() : 1);
  const x = (t: number) => ((t - start) / (end - start)) * plotW;
  const y = (v: number) => top + plotH - (v / 112) * plotH;

  const runsOut = $derived(f?.outlook === "runsOut");
  const color = $derived(f ? `var(--${loadTone(runsOut ? Math.max(f.used, 85) : f.used)})` : "var(--data)");
  const gradId = `pace-${Math.random().toString(36).slice(2)}`;

  const samples = $derived.by(() => {
    if (!f) return [];
    const key = w.kind === "five_hour" ? "fiveHour" : "sevenDay";
    const resetKey = w.kind === "five_hour" ? "fiveHourResetsAt" : "sevenDayResetsAt";
    const reset = new Date(w.resetsAt).getTime();
    const recorded: [number, number][] = [];
    for (const p of points) {
      const v = p[key as "fiveHour"], r = p[resetKey as "fiveHourResetsAt"];
      if (v === undefined || !r) continue;
      const at = new Date(p.at).getTime();
      if (Math.abs(new Date(r).getTime() - reset) >= 300_000 || at < start || at > now.getTime()) continue;
      recorded.push([at, v]);
    }
    const out: [number, number][] = [[start, 0], ...recorded];
    const last = out[out.length - 1];
    if (last[1] !== w.reported || last[0] < now.getTime() - 60_000) out.push([now.getTime(), w.reported]);
    return out;
  });

  const linePath = $derived(monotonePath(samples.map(([t, v]) => ({ x: x(t), y: y(v) }))));
  const areaPath = $derived(samples.length ? `${linePath}L${x(samples[samples.length - 1][0])},${y(0)}L${x(samples[0][0])},${y(0)}Z` : "");

  const forecastEnd = $derived.by((): [number, number] | undefined => {
    if (!f) return undefined;
    if (f.outlook === "runsOut" && f.runsOutAt) return [new Date(f.runsOutAt).getTime(), 100];
    if (f.outlook === "lastsUntilReset") return [end, f.projected ?? f.used];
    return undefined;
  });

  const xTicks = $derived(f ? (w.kind === "five_hour" ? hourStarts(new Date(start), new Date(end)) : dayStarts(new Date(start), new Date(end))) : []);
  function xLabel(d: Date) {
    return w.kind === "five_hour"
      ? `${d.getHours()}:00`
      : new Intl.DateTimeFormat(undefined, { weekday: "short" }).format(d);
  }
  const yTicks = $derived(compact ? [0, 100] : [0, 50, 100]);
  const label = $derived(f ? outlookSentence(f, w.kind, now).text : "");
</script>

{#if f}
  <div class="chart" bind:clientWidth={width} style="height:{height}px" role="img" aria-label={label}>
    <svg {width} {height}>
      <defs>
        <linearGradient id={gradId} x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" stop-color={color} stop-opacity="0.32" />
          <stop offset="1" stop-color={color} stop-opacity="0.02" />
        </linearGradient>
      </defs>
      {#each yTicks as v}
        <line x1="0" x2={plotW} y1={y(v)} y2={y(v)} stroke="var(--rule)" />
        <text x={plotW + 6} y={y(v) + 3} class="axis">{v}%</text>
      {/each}
      {#each xTicks as d}
        <text x={x(d.getTime())} y={height - 3} class="axis" text-anchor="middle">{xLabel(d)}</text>
      {/each}
      <line x1={x(start)} y1={y(0)} x2={x(end)} y2={y(100)} stroke="var(--faint)" stroke-opacity="0.7" stroke-width="1" stroke-dasharray="2 3" />
      <path d={areaPath} fill="url(#{gradId})" />
      <path d={linePath} fill="none" stroke={color} stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" />
      {#if forecastEnd}
        {@const ex = x(forecastEnd[0])}
        {@const ey = y(forecastEnd[1])}
        <line x1={x(now.getTime())} y1={y(f.used)} x2={ex} y2={ey} stroke={color} stroke-width="1.5" stroke-dasharray="4 3" />
        <circle cx={ex} cy={ey} r="3.5" fill="var(--sheet)" stroke={color} stroke-width="1.5" />
        {@const nearEdge = ex > plotW - 70}
        <text x={ex} y={ey - 7} class="flag" fill={color} text-anchor={nearEdge ? "end" : "start"} dx={nearEdge ? -2 : 2}>
          {forecastEnd[1] >= 100 ? fmt.moment(new Date(forecastEnd[0]), now) : `≈${fmt.percent(forecastEnd[1])}`}
        </text>
      {/if}
      <line x1="0" x2={plotW} y1={y(100)} y2={y(100)} stroke="var(--border)" />
      <line x1={x(now.getTime())} x2={x(now.getTime())} y1={top - 4} y2={y(0)} stroke="var(--faint)" stroke-opacity="0.5" />
      <circle cx={x(now.getTime())} cy={y(f.used)} r="9" fill={color} fill-opacity="0.22" />
      <circle cx={x(now.getTime())} cy={y(f.used)} r="4" fill={color} />
    </svg>
  </div>
{:else}
  <div class="reset t-meta c-muted" style="min-height:{height}px">This window has reset. The chart starts again with the next Claude reply.</div>
{/if}

<style>
  .chart { width: 100%; position: relative; }
  svg { display: block; overflow: visible; }
  .axis { font-size: 9px; fill: var(--faint); font-family: var(--font-text); }
  .flag { font-size: 10px; font-weight: 600; font-variant-numeric: tabular-nums; font-family: var(--font-text); }
  .reset { display: flex; align-items: center; justify-content: center; }
</style>
