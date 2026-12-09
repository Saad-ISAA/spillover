<script lang="ts">
  // The small macOS-style switch: data hue when on.
  let { checked, disabled = false, label, onchange }: { checked: boolean; disabled?: boolean; label?: string; onchange: (on: boolean) => void } = $props();
</script>

<button class="switch" class:on={checked} role="switch" aria-checked={checked} aria-label={label} {disabled}
  onclick={() => onchange(!checked)}><span></span></button>

<style>
  .switch {
    width: 32px; height: 18px; border-radius: 9px; border: 0; padding: 0; flex: none; position: relative;
    background: var(--track); transition: background-color 0.18s ease;
  }
  .switch span {
    position: absolute; top: 2px; left: 2px; width: 14px; height: 14px; border-radius: 50%; background: #fff;
    box-shadow: 0 0.5px 1.5px rgba(0, 0, 0, 0.3); transition: transform 0.18s ease;
  }
  .switch.on { background: var(--data); }
  .switch.on span { transform: translateX(14px); }
  .switch:disabled { opacity: 0.45; }
</style>
