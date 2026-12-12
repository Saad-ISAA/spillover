<script lang="ts">
  // One figure in a row of equal tiles: a label, a hero value, an optional one-line sub-line (or a
  // change with an arrow) and an optional sparkline pinned to the bottom. Every tile in a row has
  // the same size whatever it holds; long text is cut to one line.
  import type { Tone } from "../lib/types";
  import { toneVar } from "../lib/fmt";
  import Sparkline from "../charts/Sparkline.svelte";
  import Icon from "./Icon.svelte";

  let {
    label, value, sub, subTone = "neutral", subIcon, delta, spark, sparkColor = "var(--data)", valueTone = "neutral",
    small = false, loading = false, onclick, link, title,
  }: {
    label: string;
    value: string;
    sub?: string;
    subTone?: Tone;
    subIcon?: "warning" | "failure" | "success" | "info";
    /** A change against an earlier period: the sign picks the arrow; the text stays muted. */
    delta?: { change: number; text: string };
    spark?: number[];
    sparkColor?: string;
    valueTone?: Tone;
    /** A word rather than a figure (a model name, a state): set smaller, in the text face. */
    small?: boolean;
    loading?: boolean;
    onclick?: () => void;
    link?: { text: string; onclick: () => void };
    title?: string;
  } = $props();

  // A change in usage is neither good nor bad: muted text, with the arrow giving the direction.
  const arrow = $derived(!delta || Math.round(delta.change * 100) === 0 ? "→" : delta.change > 0 ? "↑" : "↓");
</script>

{#snippet body()}
  <span class="label t-meta c-muted truncate">{label}</span>
  {#if loading}
    <span class="skeleton" style="width:60%;height:22px"></span>
    <span class="skeleton" style="width:40%;height:10px"></span>
  {:else}
    <span class="value truncate" class:fig={!small} class:small style:color={valueTone === "neutral" ? "var(--text)" : toneVar(valueTone)}>{value}</span>
    {#if delta}
      <span class="sub t-meta truncate c-muted"><span aria-hidden="true">{arrow}</span> {delta.text}</span>
    {:else if sub || link}
      <span class="sub t-meta row" style="gap:6px;min-width:0">
        {#if subIcon}<span class="ico" style:color={toneVar(subTone)}><Icon name={subIcon} size={11} stroke={2.2} /></span>{/if}
        {#if sub}<span class="truncate" style:color={subTone === "neutral" ? "var(--faint)" : toneVar(subTone)}>{sub}</span>{/if}
        {#if link}
          <button class="btn-link" onclick={(e) => { e.stopPropagation(); link.onclick(); }}>{link.text}</button>
        {/if}
      </span>
    {/if}
    {#if spark && spark.length > 1}
      <div class="spark"><Sparkline values={spark} color={sparkColor} height={20} label="{label}, last {spark.length} days" /></div>
    {/if}
  {/if}
{/snippet}

{#if onclick}
  <div class="tile clickable" role="button" tabindex="0" {title} {onclick} onkeydown={(e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); onclick(); } }}>
    {@render body()}
  </div>
{:else}
  <div class="tile" {title}>{@render body()}</div>
{/if}

<style>
  .tile {
    height: 112px; min-width: 0; box-sizing: border-box; overflow: hidden; position: relative;
    display: flex; flex-direction: column; gap: 3px; padding: 14px 16px;
    background: var(--sheet); border: 1px solid var(--border); border-radius: 10px; text-align: left;
  }
  .clickable:hover { background: color-mix(in srgb, var(--active) 45%, var(--sheet)); }
  .clickable:focus-visible { outline: 2px solid var(--data); outline-offset: 1px; }
  .value { font-size: 24px; font-weight: 650; line-height: 1.2; }
  .value.small { font-size: 15px; font-weight: 600; line-height: 1.6; margin: 2px 0 1px; }
  .sub { min-width: 0; }
  .ico { display: inline-flex; flex: none; }
  .spark { position: absolute; left: 16px; right: 16px; bottom: 12px; }
  .skeleton { display: block; border-radius: 4px; background: var(--raised); margin-top: 4px; }
</style>
