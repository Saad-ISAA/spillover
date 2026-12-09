<script lang="ts">
  // A ranked list where each row carries a thin proportional bar: grey, the top row in ink.
  import { fmt } from "../lib/fmt";

  let { rows }: { rows: { id: string; label: string; detail?: string; value: number }[] } = $props();
  const top = $derived(Math.max(1, ...rows.map((r) => r.value)));
</script>

<div class="list">
  {#each rows as row, i (row.id)}
    <div class="item">
      <div class="line">
        <span class="label truncate">{row.label}</span>
        {#if row.detail}<span class="detail truncate">{row.detail}</span>{/if}
        <span class="spacer"></span>
        <span class="value tnum" style="color:{i === 0 ? 'var(--text)' : 'var(--muted)'}">{fmt.tokens(row.value)}</span>
      </div>
      <div class="bar" style="width:max(2px, {(row.value / top) * 100}%);background:{i === 0 ? 'var(--text)' : 'var(--faint)'};opacity:{i === 0 ? 1 : 0.45}"></div>
    </div>
  {/each}
</div>

<style>
  .list { display: flex; flex-direction: column; gap: 10px; }
  .item { display: flex; flex-direction: column; gap: 4px; }
  .line { display: flex; align-items: baseline; gap: 8px; min-width: 0; }
  .label { font-size: var(--t-body); color: var(--text); }
  .detail { font-size: var(--t-meta); color: var(--faint); }
  .value { font-size: var(--t-body); flex: none; }
  .bar { height: 2px; border-radius: 1px; }
</style>
