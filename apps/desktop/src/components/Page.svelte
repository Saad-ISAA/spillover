<script lang="ts">
  // Section page on the sheet: a noun title, one line about the data, actions on the right.
  import type { Snippet } from "svelte";
  import type { Tone } from "../lib/types";
  import { toneVar } from "../lib/fmt";
  import BannerView from "./BannerView.svelte";
  import Icon from "./Icon.svelte";

  let { title, subtitle, tone = "neutral", dismiss, actions, children }: {
    title: string; subtitle: string; tone?: Tone; dismiss?: () => void; actions?: Snippet; children: Snippet;
  } = $props();
</script>

<div class="scroll">
  <div class="page">
    <header>
      <div class="head">
        <h1 class="t-title">{title}</h1>
        <div class="sub">
          <span class="t-body selectable" style="color:{tone === 'neutral' ? 'var(--muted)' : toneVar(tone)}">{subtitle}</span>
          {#if dismiss}
            <button class="x" title="Hide this until the limit resets" aria-label="Dismiss" onclick={dismiss}><Icon name="close" size={10} stroke={3.2} /></button>
          {/if}
        </div>
      </div>
      {#if actions}<div class="actions">{@render actions()}</div>{/if}
    </header>
    <BannerView />
    {@render children()}
  </div>
</div>

<style>
  .scroll { height: 100%; overflow-y: auto; }
  .page { padding: 28px; max-width: 1080px; display: flex; flex-direction: column; gap: 24px; }
  header { display: flex; align-items: flex-start; gap: 16px; }
  .head { flex: 1; display: flex; flex-direction: column; gap: 4px; min-width: 0; }
  h1 { margin: 0; color: var(--text); line-height: 1.2; }
  .sub { display: flex; align-items: baseline; gap: 8px; }
  .actions { display: flex; gap: 8px; align-items: center; flex: none; }
  .x { background: none; border: 0; padding: 0; color: var(--faint); display: inline-flex; }
</style>
