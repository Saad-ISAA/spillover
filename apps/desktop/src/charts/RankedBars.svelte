<script lang="ts" module>
  export interface RankedRow { id: string; label: string; detail?: string; value: number; color?: string; secondary?: string }
</script>

<script lang="ts">
  // A ranked list where each row carries a thin proportional bar in the entity's colour (grey when
  // it has none). Six rows, then "Show all".
  import { fmt } from "../lib/fmt";

  let { rows, format = fmt.tokens, limit = 6, empty = "Nothing yet." }:
    { rows: RankedRow[]; format?: (n: number) => string; limit?: number; empty?: string } = $props();
  let all = $state(false);
  const top = $derived(Math.max(1, ...rows.map((r) => r.value)));
  const shown = $derived(all ? rows : rows.slice(0, limit));
</script>

<div class="list">
  {#each shown as row (row.id)}
    <div class="item">
      <div class="line">
        <span class="label truncate" title={row.label}>{row.label}</span>
        {#if row.detail}<span class="detail truncate">{row.detail}</span>{/if}
        <span class="spacer"></span>
        {#if row.secondary}<span class="secondary tnum">{row.secondary}</span>{/if}
        <span class="value fig">{format(row.value)}</span>
      </div>
      <div class="track"><div class="bar" style="width:max(3px, {(row.value / top) * 100}%);background:{row.color ?? 'var(--faint)'}"></div></div>
    </div>
  {:else}
    <span class="t-body c-muted">{empty}</span>
  {/each}
  {#if rows.length > limit}
    <button class="btn-link" style="align-self:flex-start" onclick={() => (all = !all)}>{all ? "Show fewer" : `Show all ${rows.length}`}</button>
  {/if}
</div>

<style>
  .list { display: flex; flex-direction: column; gap: 10px; }
  .item { display: flex; flex-direction: column; gap: 5px; }
  .line { display: flex; align-items: baseline; gap: 8px; min-width: 0; }
  .label { font-size: var(--t-body); color: var(--text); }
  .detail { font-size: var(--t-meta); color: var(--faint); }
  .secondary { font-size: var(--t-meta); color: var(--faint); flex: none; }
  .value { font-size: var(--t-body); font-weight: 600; color: var(--text); flex: none; }
  .track { height: 4px; }
  .bar { height: 4px; border-radius: 2px; }
</style>
