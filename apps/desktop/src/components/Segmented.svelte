<script lang="ts" generics="T">
  // A small set of exclusive choices on a raised track; the chosen one sits on the sheet.
  let { options, value, onchange }: { options: { value: T; title: string }[]; value: T; onchange: (v: T) => void } = $props();
</script>

<div class="seg" role="radiogroup">
  {#each options as o (o.title)}
    {@const chosen = o.value === value}
    <button class:chosen role="radio" aria-checked={chosen} onclick={() => onchange(o.value)}>{o.title}</button>
  {/each}
</div>

<style>
  .seg {
    display: inline-flex; gap: 2px; padding: 2px; flex: none;
    background: var(--raised); border: 1px solid var(--rule); border-radius: 8px;
  }
  button {
    font-size: var(--t-meta); font-weight: 500; color: var(--muted); height: 22px; padding: 0 10px;
    border: 1px solid transparent; border-radius: 6px; background: transparent; white-space: nowrap;
    transition: background-color 0.15s ease, color 0.15s ease;
  }
  button.chosen { color: var(--text); background: var(--sheet); border-color: var(--border); }
</style>
