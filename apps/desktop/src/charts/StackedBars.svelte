<script lang="ts" module>
  export interface StackSeries { id: string; label: string; color: string; hatch?: boolean }
  let seq = 0;
</script>

<script lang="ts">
  // Day columns stacked by series (bottom first, in the order given): a legend row for two or more
  // series, a y-axis on the right, thin columns with a 4px rounded top and a square base, a 2px
  // surface gap between segments, and a tooltip per day whose hit target is the whole column.
  import { fmt, localDay } from "../lib/fmt";
  import { columnPath, niceTicks } from "../lib/chart";
  import { stackColumn } from "../lib/series";

  let { days, series, matrix, height = 220, today, format = fmt.tokens, label = "Tokens per day" }: {
    days: string[]; series: StackSeries[]; matrix: number[][]; height?: number; today?: string;
    format?: (n: number) => string; label?: string;
  } = $props();

  const uid = `sb${++seq}`;
  let width = $state(500);
  let hover = $state<number | undefined>(undefined);
  const axisW = 44, axisH = 18, top = 8, gap = 2;
  const plotW = $derived(Math.max(10, width - axisW));
  const plotH = $derived(height - axisH - top);
  const totals = $derived(matrix.map((col) => col.reduce((s, v) => s + Math.max(0, v), 0)));
  const ticks = $derived(niceTicks(Math.max(1, ...totals), 4));
  const max = $derived(ticks[ticks.length - 1] || 1);
  const slot = $derived(plotW / Math.max(1, days.length));
  const barW = $derived(Math.max(2, Math.min(24, slot * 0.62)));
  const stride = $derived(days.length > 21 ? 5 : days.length > 10 ? 2 : 1);
  const y = (v: number) => top + plotH - (v / max) * plotH;

  /** Each segment's rectangle: true to scale at its top, shortened by the gap at its bottom. */
  const columns = $derived(matrix.map((col) => {
    const stack = stackColumn(col);
    const nonzero = col.map((v, i) => (v > 0 ? i : -1)).filter((i) => i >= 0);
    const first = nonzero[0], last = nonzero[nonzero.length - 1];
    return stack.flatMap(([y0, y1], i) => {
      if (col[i] <= 0) return [];
      const yt = y(y1);
      const yb = y(y0) - (i === first ? 0 : gap);
      const h = yb - yt;
      if (h <= 0.25) return [];
      return [{ i, yt, h, round: i === last }];
    });
  }));

  function dayLabel(iso: string) {
    if (iso === today) return "Today";
    const d = localDay(iso);
    return days.length > 7
      ? new Intl.DateTimeFormat(undefined, { day: "numeric", month: "short" }).format(d)
      : new Intl.DateTimeFormat(undefined, { weekday: "short" }).format(d);
  }
  const longDay = (iso: string) => new Intl.DateTimeFormat(undefined, { weekday: "short", day: "numeric", month: "short" }).format(localDay(iso));
  const fillOf = (s: StackSeries) => (s.hatch ? `url(#${uid}-h-${series.indexOf(s)})` : s.color);
  const swatch = (s: StackSeries) =>
    s.hatch ? `background:repeating-linear-gradient(135deg, ${s.color} 0 2px, color-mix(in srgb, ${s.color} 45%, var(--sheet)) 2px 3.5px)` : `background:${s.color}`;
  const tipLeft = $derived(hover === undefined ? 0 : (hover + 0.5) * slot);
  const flip = $derived(tipLeft > plotW * 0.6);
</script>

<div class="wrap">
  {#if series.length > 1}
    <div class="legend">
      {#each series as s (s.id)}
        <span class="key"><span class="sw" style={swatch(s)}></span><span class="truncate">{s.label}</span></span>
      {/each}
    </div>
  {/if}
  <div class="chart" bind:clientWidth={width} style="height:{height}px">
    <svg {width} {height} role="img" aria-label="{label} for the last {days.length} days. Highest day {format(Math.max(0, ...totals))}."
      onmouseleave={() => (hover = undefined)}>
      <defs>
        {#each series as s, si (s.id)}
          {#if s.hatch}
            <pattern id="{uid}-h-{si}" width="4" height="4" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">
              <rect width="4" height="4" fill={s.color} />
              <line x1="0" y1="0" x2="0" y2="4" stroke="var(--sheet)" stroke-width="1.4" stroke-opacity="0.6" />
            </pattern>
          {/if}
        {/each}
      </defs>
      {#each ticks as v}
        <line x1="0" x2={plotW} y1={y(v)} y2={y(v)} stroke="var(--rule)" />
        <text x={plotW + 8} y={y(v) + 3} class="axis">{format(v)}</text>
      {/each}
      {#if hover !== undefined}
        <rect x={hover * slot} y={top} width={slot} height={plotH} fill="var(--active)" opacity="0.55" rx="3" />
      {/if}
      {#each columns as segs, d}
        {@const x = d * slot + (slot - barW) / 2}
        {#each segs as s (s.i)}
          <path d={columnPath(x, s.yt, barW, s.h, s.round ? 4 : 0)} fill={fillOf(series[s.i])} />
        {/each}
        {#if (days.length - 1 - d) % stride === 0 || days[d] === today}
          <text x={d * slot + slot / 2} y={height - 4} class="axis" class:today={days[d] === today} text-anchor="middle">{dayLabel(days[d])}</text>
        {/if}
      {/each}
      <line x1="0" x2={plotW} y1={top + plotH + 0.5} y2={top + plotH + 0.5} stroke="var(--border)" />
      {#each days as _, d}
        <rect role="presentation" x={d * slot} y={top} width={slot} height={plotH + axisH} fill="transparent"
          onmouseenter={() => (hover = d)} />
      {/each}
    </svg>
    {#if hover !== undefined}
      {@const col = matrix[hover] ?? []}
      <div class="tip" style="left:{tipLeft}px;transform:translateX({flip ? 'calc(-100% - 14px)' : '14px'})">
        <div class="tip-day">{longDay(days[hover])}{days[hover] === today ? " (today)" : ""}</div>
        {#each [...series].reverse().filter((s) => series.length === 1 || (col[series.indexOf(s)] ?? 0) > 0) as s (s.id)}
          {@const v = col[series.indexOf(s)] ?? 0}
          <div class="tip-row">
            <span class="line-key" style={swatch(s)}></span>
            <span class="tip-name truncate">{s.label}</span>
            <span class="tip-val fig">{format(v)}</span>
          </div>
        {/each}
        {#if series.length > 1}
          <div class="tip-row total"><span class="tip-name">Total</span><span class="tip-val fig">{format(totals[hover] ?? 0)}</span></div>
        {/if}
      </div>
    {/if}
  </div>
</div>

<style>
  .wrap { display: flex; flex-direction: column; gap: 10px; min-width: 0; }
  .legend { display: flex; flex-wrap: wrap; gap: 4px 14px; }
  .key { display: inline-flex; align-items: center; gap: 6px; font-size: var(--t-meta); color: var(--muted); max-width: 220px; min-width: 0; }
  .sw { width: 9px; height: 9px; border-radius: 2px; flex: none; }
  .chart { width: 100%; position: relative; }
  svg { display: block; overflow: visible; }
  .axis { font-size: 9px; fill: var(--faint); font-family: var(--font-text); }
  .axis.today { fill: var(--muted); font-weight: 600; }
  .tip {
    position: absolute; top: 6px; pointer-events: none; z-index: 2; min-width: 150px; max-width: 260px;
    background: var(--sheet); border: 1px solid var(--border); border-radius: 8px; padding: 8px 10px;
    box-shadow: 0 4px 14px rgba(0, 0, 0, 0.08); display: flex; flex-direction: column; gap: 3px;
  }
  .tip-day { font-size: var(--t-meta); font-weight: 600; color: var(--muted); margin-bottom: 2px; }
  .tip-row { display: flex; align-items: center; gap: 7px; font-size: var(--t-meta); color: var(--muted); }
  .tip-row.total { border-top: 1px solid var(--rule); padding-top: 4px; margin-top: 2px; color: var(--text); font-weight: 600; }
  .line-key { width: 10px; height: 3px; border-radius: 1.5px; flex: none; }
  .tip-name { flex: 1; min-width: 0; }
  .tip-val { color: var(--text); font-weight: 600; font-size: 12px; }
</style>
