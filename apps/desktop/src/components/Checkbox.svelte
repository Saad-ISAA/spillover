<script lang="ts">
  let { checked, disabled = false, label, title, onchange }: { checked: boolean; disabled?: boolean; label: string; title?: string; onchange: (on: boolean) => void } = $props();
</script>

<label class="check" class:disabled {title}>
  <input type="checkbox" {checked} {disabled} onchange={(e) => onchange((e.currentTarget as HTMLInputElement).checked)} />
  <span>{label}</span>
</label>

<style>
  .check { display: inline-flex; align-items: center; gap: 6px; font-size: var(--t-body); color: var(--text); }
  .check.disabled { opacity: 0.45; }
  input { accent-color: var(--data); width: 14px; height: 14px; margin: 0; }
</style>
