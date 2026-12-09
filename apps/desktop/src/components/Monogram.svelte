<script lang="ts">
  import { app } from "../lib/app.svelte";
  import { identityIndex } from "../lib/fmt";

  let { id, size = 22 }: { id: string; size?: number } = $props();
  const account = $derived(app.account(id));
  const hue = $derived(identityIndex(app.accounts, id));
</script>

<span
  class="mono-gram fig"
  aria-hidden="true"
  style="width:{size}px;height:{size}px;border-radius:{size * 0.3}px;font-size:{size * 0.5}px;background:var(--id{hue}-tint);color:var(--id{hue}-ink)"
>{(account?.name ?? id).slice(0, 1).toUpperCase()}</span>

<style>
  .mono-gram {
    display: inline-flex; align-items: center; justify-content: center; flex: none;
    font-weight: 700; line-height: 1;
  }
</style>
