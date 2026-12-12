<script lang="ts" generics="T extends string">
  // Page-level tabs, underlined. The page keeps the choice (app.tabs) while the app runs.
  let { options, value, onchange, label }:
    { options: { value: T; title: string }[]; value: T; onchange: (v: T) => void; label: string } = $props();

  function key(e: KeyboardEvent, i: number) {
    const by = e.key === "ArrowRight" ? 1 : e.key === "ArrowLeft" ? -1 : 0;
    if (!by) return;
    e.preventDefault();
    const next = options[(i + by + options.length) % options.length];
    onchange(next.value);
    (e.currentTarget as HTMLElement).parentElement?.querySelectorAll("button")[options.indexOf(next)]?.focus();
  }
</script>

<div class="tabs" role="tablist" aria-label={label}>
  {#each options as o, i (o.value)}
    {@const on = o.value === value}
    <button role="tab" class:on aria-selected={on} tabindex={on ? 0 : -1} onclick={() => onchange(o.value)} onkeydown={(e) => key(e, i)}>{o.title}</button>
  {/each}
</div>

<style>
  .tabs { display: flex; gap: 22px; border-bottom: 1px solid var(--border); }
  button {
    position: relative; height: 32px; padding: 0 1px; border: 0; background: none; white-space: nowrap;
    font-size: var(--t-body); font-weight: 500; color: var(--muted);
  }
  button:hover { color: var(--text); }
  button.on { color: var(--text); font-weight: 600; }
  button.on::after { content: ""; position: absolute; left: 0; right: 0; bottom: -1px; height: 2px; border-radius: 1px; background: var(--text); }
  button:focus-visible { outline: 2px solid var(--data); outline-offset: 2px; border-radius: 3px; }
</style>
