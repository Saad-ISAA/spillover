<script lang="ts">
  import { app } from "../lib/app.svelte";
  import Notice from "./Notice.svelte";
  import Icon from "./Icon.svelte";
</script>

{#if app.banner}
  {@const b = app.banner}
  <Notice icon={b.kind === "info" ? "info" : b.kind === "success" ? "success" : "warning"}
    tone={b.kind === "info" ? "neutral" : b.kind === "success" ? "positive" : "negative"} text={b.text}>
    {#snippet action()}
      <button class="x" aria-label="Dismiss" onclick={() => (app.banner = undefined)}><Icon name="close" size={11} stroke={3} /></button>
    {/snippet}
  </Notice>
{/if}
{#if app.trouble}<Notice icon="clock" tone="neutral" text={app.trouble} />{/if}

<style>
  .x { background: none; border: 0; padding: 0; color: var(--faint); display: flex; }
</style>
