<script lang="ts">
  // A sheet over the window, like the macOS app's sheets and confirmation dialogs.
  import type { Snippet } from "svelte";
  let { width = 480, onclose, children }: { width?: number; onclose: () => void; children: Snippet } = $props();
</script>

<svelte:window onkeydown={(e) => { if (e.key === "Escape") onclose(); }} />
<div class="scrim" role="presentation" onclick={(e) => { if (e.target === e.currentTarget) onclose(); }}>
  <div class="sheet" role="dialog" aria-modal="true" style="width:{width}px;max-width:calc(100% - 24px)">{@render children()}</div>
</div>

<style>
  .scrim { position: fixed; inset: 0; background: rgba(0, 0, 0, 0.25); display: flex; align-items: flex-start; justify-content: center; padding-top: 56px; z-index: 50; }
  .sheet {
    background: var(--sheet); border: 1px solid var(--border); border-radius: 12px; padding: 24px;
    box-shadow: 0 18px 50px rgba(0, 0, 0, 0.22); display: flex; flex-direction: column; gap: 18px; max-height: calc(100% - 80px); overflow-y: auto;
  }
</style>
