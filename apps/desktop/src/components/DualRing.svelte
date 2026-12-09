<script lang="ts">
  // Two concentric rings: the session limit outside, the week inside, each in its load colour,
  // with the session figure in the middle.
  import { fmt, loadTone } from "../lib/fmt";

  let { session, week, size = 54 }: { session?: number; week?: number; size?: number } = $props();
  const outer = $derived(size * 0.12);
  const inner = $derived(size * 0.09);
  const gap = $derived(size * 0.05);

  function ring(diameter: number, width: number) {
    const r = (diameter - width) / 2;
    return { r, circ: 2 * Math.PI * r };
  }
  const o = $derived(ring(size, outer));
  const i = $derived(ring(size - 2 * (outer + gap), inner));
</script>

<div class="dual" style="width:{size}px;height:{size}px" aria-hidden="true">
  <svg width={size} height={size} viewBox="0 0 {size} {size}">
    <g transform="rotate(-90 {size / 2} {size / 2})">
      <circle cx={size / 2} cy={size / 2} r={o.r} fill="none" stroke="var(--track)" stroke-opacity="0.9" stroke-width={outer} />
      {#if session !== undefined && session > 0}
        <circle cx={size / 2} cy={size / 2} r={o.r} fill="none" stroke="var(--{loadTone(session)})" stroke-width={outer}
          stroke-linecap="round" stroke-dasharray="{(o.circ * Math.min(session, 100)) / 100} {o.circ}" />
      {/if}
      <circle cx={size / 2} cy={size / 2} r={i.r} fill="none" stroke="var(--track)" stroke-opacity="0.9" stroke-width={inner} />
      {#if week !== undefined && week > 0}
        <circle cx={size / 2} cy={size / 2} r={i.r} fill="none" stroke="var(--{loadTone(week)})" stroke-width={inner}
          stroke-linecap="round" stroke-dasharray="{(i.circ * Math.min(week, 100)) / 100} {i.circ}" />
      {/if}
    </g>
  </svg>
  <span class="fig" style="font-size:{size * 0.2}px;color:{session === undefined ? 'var(--faint)' : 'var(--text)'}">{session === undefined ? "–" : fmt.percent(session)}</span>
</div>

<style>
  .dual { position: relative; flex: none; display: flex; align-items: center; justify-content: center; }
  svg { position: absolute; inset: 0; }
  span { position: relative; font-weight: 700; }
</style>
