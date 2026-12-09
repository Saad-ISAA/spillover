<script lang="ts">
  // A thin horizontal meter with an optional even-pace tick.
  import { loadTone } from "../lib/fmt";

  let { percent, paceFraction, height = 5 }: { percent?: number; paceFraction?: number; height?: number } = $props();
</script>

<div class="meter" style="height:{height + 6}px">
  <div class="track" style="height:{height}px;border-radius:{height}px">
    {#if percent !== undefined && percent > 0}
      <div class="fill" style="width:max({height}px, {Math.min(percent, 100)}%);background:var(--{loadTone(percent)});border-radius:{height}px"></div>
    {/if}
  </div>
  {#if paceFraction !== undefined && paceFraction > 0.01 && paceFraction < 0.99}
    <div class="tick" style="left:calc({paceFraction * 100}% - 0.75px);height:{height + 6}px"></div>
  {/if}
</div>

<style>
  .meter { position: relative; display: flex; align-items: center; width: 100%; }
  .track { position: relative; width: 100%; background: var(--track); overflow: hidden; }
  .fill { position: absolute; left: 0; top: 0; bottom: 0; }
  .tick { position: absolute; top: 0; width: 1.5px; background: var(--text); opacity: 0.55; }
</style>
