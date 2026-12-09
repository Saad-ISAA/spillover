<script lang="ts">
  // A watch-style open arc (270°, gap at the bottom) showing how much of a limit is used. The
  // small tick marks where an even pace would be right now.
  import { fmt, loadTone } from "../lib/fmt";

  let {
    percent, paceFraction, size = 64, lineWidth = 7, showsValue = true, caption,
  }: { percent?: number; paceFraction?: number; size?: number; lineWidth?: number; showsValue?: boolean; caption?: string } = $props();

  const sweep = 0.75;
  const r = $derived((size - lineWidth) / 2);
  const c = $derived(size / 2);

  function point(fraction: number, radius: number) {
    const a = ((135 + 360 * sweep * fraction) * Math.PI) / 180;
    return { x: c + radius * Math.cos(a), y: c + radius * Math.sin(a) };
  }
  function arc(fraction: number) {
    const s = point(0, r), e = point(fraction, r);
    const large = 360 * sweep * fraction > 180 ? 1 : 0;
    return `M ${s.x} ${s.y} A ${r} ${r} 0 ${large} 1 ${e.x} ${e.y}`;
  }
  const tick = $derived.by(() => {
    if (paceFraction === undefined || paceFraction <= 0.02 || paceFraction >= 0.98) return undefined;
    const inner = point(paceFraction, r - lineWidth / 2 - 2), outer = point(paceFraction, r + lineWidth / 2 + 2);
    return { inner, outer };
  });
</script>

<div class="arc" style="width:{size}px;height:{size}px">
  <svg width={size} height={size} viewBox="0 0 {size} {size}" aria-hidden="true">
    <path d={arc(1)} fill="none" stroke="var(--track)" stroke-width={lineWidth} stroke-linecap="round" />
    {#if percent !== undefined && percent > 0}
      <path d={arc(Math.min(percent, 100) / 100)} fill="none" stroke="var(--{loadTone(percent)})" stroke-width={lineWidth} stroke-linecap="round" />
    {/if}
    {#if tick}
      <line x1={tick.inner.x} y1={tick.inner.y} x2={tick.outer.x} y2={tick.outer.y} stroke="var(--text)" stroke-opacity="0.55" stroke-width="1.5" stroke-linecap="round" />
    {/if}
  </svg>
  {#if showsValue}
    <div class="value">
      <span class="fig" style="font-size:{size * 0.26}px;font-weight:700;color:{percent === undefined ? 'var(--faint)' : 'var(--text)'}">{percent === undefined ? "–" : fmt.percent(percent)}</span>
      {#if caption}<span class="caption" style="font-size:{Math.max(9, size * 0.14)}px">{caption}</span>{/if}
    </div>
  {/if}
</div>

<style>
  .arc { position: relative; flex: none; }
  svg { position: absolute; inset: 0; }
  .value { position: absolute; inset: 0; display: flex; flex-direction: column; align-items: center; justify-content: center; line-height: 1.1; }
  .caption { color: var(--faint); font-weight: 500; }
</style>
