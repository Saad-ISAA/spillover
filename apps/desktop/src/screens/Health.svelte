<script lang="ts">
  import { onMount } from "svelte";
  import { app } from "../lib/app.svelte";
  import { fmt, toneVar } from "../lib/fmt";
  import type { HealthCheck, Tone } from "../lib/types";
  import Page from "../components/Page.svelte";
  import Icon from "../components/Icon.svelte";
  import SectionHeader from "../components/SectionHeader.svelte";

  const failures = $derived(app.health.filter((h) => h.status === "failure").length);
  const warnings = $derived(app.health.filter((h) => h.status === "warning").length);
  const subtitle = $derived(
    !app.health.length
      ? "Read-only checks of files, permissions, logins, editors and terminals."
      : failures + warnings === 0
        ? `All ${app.health.length} checks pass.`
        : `${fmt.plural(failures, "problem")} and ${fmt.plural(warnings, "warning")} in ${app.health.length} checks.`,
  );
  const icon = { ok: "success", warning: "warning", failure: "failure", info: "info" } as const;
  const tone: Record<HealthCheck["status"], Tone> = { ok: "positive", warning: "warning", failure: "negative", info: "neutral" };
  onMount(() => { if (!app.health.length) void app.runHealthChecks(); });
</script>

<Page title="Health" {subtitle} tone={failures > 0 ? "negative" : warnings > 0 ? "warning" : "neutral"}>
  {#snippet actions()}
    <button class="btn-quiet" disabled={app.checkingHealth} onclick={() => app.runHealthChecks()}>{app.checkingHealth ? "Checking…" : "Run checks"}</button>
  {/snippet}

  <div class="col">
    {#if !app.health.length}<div class="none t-body c-muted">{app.checkingHealth ? "Checking…" : "No results yet."}</div>{/if}
    {#each app.health as check, i (check.id)}
      {#if i > 0}<div class="rule"></div>{/if}
      <div class="check">
        <span class="ic"><Icon name={icon[check.status]} size={14} stroke={2.4} color={toneVar(tone[check.status])} /></span>
        <div class="col" style="gap:2px;min-width:0">
          <span class="t-strong">{check.title}</span>
          <span class="t-meta c-muted selectable">{check.detail}</span>
        </div>
      </div>
    {/each}
  </div>

  <div class="col" style="gap:8px">
    <SectionHeader title="Recent launches" large />
    <span class="t-meta c-muted">Every time Claude starts through Spillover: which account it got, or why it was refused. Arguments and prompts are never recorded.</span>
    <div class="launches">
      {#if !(app.state?.launches.length)}<span class="t-body c-muted">None yet.</span>{/if}
      {#each (app.state?.launches ?? []).slice(0, 30) as line}
        <span class="mono c-text truncate selectable">{line}</span>
      {/each}
    </div>
  </div>
</Page>

<style>
  .check { display: flex; gap: 12px; padding: 10px 0; align-items: flex-start; }
  .ic { width: 16px; flex: none; padding-top: 1px; display: flex; }
  .launches { display: flex; flex-direction: column; gap: 4px; padding: 14px; background: var(--raised); border-radius: 10px; }
  .none { min-height: 60px; display: flex; align-items: center; justify-content: center; }
</style>
