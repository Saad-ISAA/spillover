<script lang="ts">
  // Seven small day bars with day initials: this week's load at a glance (today in the data hue).
  import type { UsageSummary } from "../lib/types";
  import { fmt } from "../lib/fmt";

  let { summary, height = 28 }: { summary?: UsageSummary; height?: number } = $props();
  const days = $derived(summary?.week ?? []);
  const top = $derived(Math.max(1, ...days.map((d) => d.tokens)));
</script>

<div class="strip" role="img" aria-label="Tokens per day this week">
  {#each days as d, i (d.date)}
    <div class="day">
      <div class="track" style="height:{height}px">
        {#if d.tokens > 0}
          <div class="fill" style="height:{Math.max(2, (height * d.tokens) / top)}px;background:{i === days.length - 1 ? 'var(--data)' : 'var(--faint)'};opacity:{i === days.length - 1 ? 1 : 0.55}"></div>
        {/if}
      </div>
      <span>{fmt.dayInitial(d.date)}</span>
    </div>
  {/each}
</div>

<style>
  .strip { display: flex; align-items: flex-end; gap: 5px; }
  .day { display: flex; flex-direction: column; align-items: center; gap: 3px; }
  .track { width: 8px; background: var(--track); border-radius: 1.5px; position: relative; display: flex; align-items: flex-end; overflow: hidden; }
  .fill { width: 100%; border-radius: 1.5px; }
  span { font-size: 9px; font-weight: 500; color: var(--faint); }
</style>
