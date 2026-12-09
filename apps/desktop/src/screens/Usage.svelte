<script lang="ts">
  // Usage analytics for one account at a time: tokens per day, the limit history, and where the
  // tokens went (models and folders).
  import { app } from "../lib/app.svelte";
  import { fmt } from "../lib/fmt";
  import type { WindowKind } from "../lib/types";
  import Page from "../components/Page.svelte";
  import Monogram from "../components/Monogram.svelte";
  import Segmented from "../components/Segmented.svelte";
  import Switch from "../components/Switch.svelte";
  import SectionHeader from "../components/SectionHeader.svelte";
  import DailyTokensChart from "../charts/DailyTokensChart.svelte";
  import LimitHistoryChart from "../charts/LimitHistoryChart.svelte";
  import BarList from "../charts/BarList.svelte";

  let profileId = $state<string | undefined>(undefined);
  let historyKind = $state<WindowKind>("seven_day");
  const profile = $derived(app.account(profileId) ?? app.focus);
  const report = $derived(profile ? app.usage[profile.id] : undefined);
  const machine = $derived(app.platform === "linux" ? "this computer's" : "this Mac's");

  function setDays(d: number) {
    app.reportDays = d;
    void app.scanUsage();
  }
</script>

<Page title="Usage" subtitle="Token totals from {machine} session logs, and the limits Claude reported, for one account at a time.">
  {#snippet actions()}
    <button class="btn-quiet" disabled={app.scanning} onclick={() => app.scanUsage()}>{app.scanning ? "Scanning…" : "Rescan logs"}</button>
  {/snippet}

  <div class="col" style="gap:12px">
    <div class="row" style="gap:4px">
      {#each app.accounts as a (a.id)}
        {@const on = a.id === profile?.id}
        <button class="acct" class:on onclick={() => (profileId = a.id)}>
          <Monogram id={a.id} size={16} />
          <span>{a.name}</span>
        </button>
      {/each}
    </div>
    <div class="row" style="gap:16px">
      <Segmented options={[{ value: 7, title: "7 days" }, { value: 14, title: "14 days" }, { value: 30, title: "30 days" }]} value={app.reportDays} onchange={setDays} />
      <span class="spacer"></span>
      {#if profile}
        <label class="row" style="gap:8px" title="Limits are checked every few minutes anyway. This also records them after every reply in terminal chats, through Claude's statusline; your own statusline keeps working.">
          <span class="t-body">Live limits in terminal chats</span>
          <Switch checked={profile.statusline} label="Live limits in terminal chats" onchange={(on) => app.setStatusline(profile.id, on)} />
        </label>
      {/if}
    </div>
  </div>

  {#if profile}
    <div class="kpis">
      {@render kpi("Tokens", report ? fmt.tokens(report.total.total) : undefined, true)}
      <div class="vr"></div>
      {@render kpi("Replies", report ? `${report.total.messages}` : undefined)}
      <div class="vr"></div>
      {@render kpi("Output", report ? fmt.tokens(report.total.output) : undefined)}
      <div class="vr"></div>
      {@render kpi("Cache read", report ? fmt.tokens(report.total.cacheRead) : undefined)}
      <div class="vr"></div>
      {@render kpi("Est. cost", report?.costUSD ? `$${report.costUSD.toFixed(2)}${report.unpricedModels.length ? "+" : ""}` : undefined, false, "Add prices in ~/.spillover/prices.json to see an estimate")}
    </div>

    <div class="split">
      <div class="panel grow" style="padding:20px">
        <SectionHeader title="Tokens per day" large>
          {#snippet trailing()}<span class="t-meta c-faint">today in teal</span>{/snippet}
        </SectionHeader>
        {#if report && report.total.messages > 0}
          <DailyTokensChart summary={report} height={268} />
        {:else}
          <div class="empty t-body c-muted">{report ? `No Claude replies in this account in the last ${app.reportDays} days.` : "Reading session logs…"}</div>
        {/if}
      </div>
      <div class="side">
        <div class="panel" style="padding:20px">
          <SectionHeader title="By model" large />
          {#if !report?.byModel.length}<div class="empty t-body c-muted">No models yet.</div>{/if}
          <BarList rows={(report?.byModel ?? []).slice(0, 4).map((m) => ({ id: m.name, label: m.name, value: m.tokens }))} />
        </div>
        <div class="panel" style="padding:20px">
          <SectionHeader title="Top folders" large />
          {#if !report?.byFolder.length}<div class="empty t-body c-muted">No folders yet.</div>{/if}
          <BarList rows={(report?.byFolder ?? []).slice(0, 4).map((m) => ({ id: m.name, label: fmt.folderName(m.name), detail: fmt.parentFolder(m.name), value: m.tokens }))} />
        </div>
      </div>
    </div>

    <div class="panel" style="padding:20px">
      <div class="row" style="align-items:baseline">
        <span class="t-section">Limit over the last 7 days</span>
        <span class="spacer"></span>
        <Segmented options={[{ value: "seven_day", title: "Weekly" }, { value: "five_hour", title: "Session" }]} value={historyKind} onchange={(v) => (historyKind = v as WindowKind)} />
      </div>
      <LimitHistoryChart points={profile.history} kind={historyKind} now={app.now} height={170} />
      <span class="t-meta c-faint">Drops to zero are resets. The dashed line marks 80%, where Spillover warns you.</span>
    </div>
    <span class="t-meta c-faint">Limits come from Claude Code's statusline, which reports them with every reply, so a quiet account's reading can be old. Message content is never read; costs appear only if you add prices in ~/.spillover/prices.json.</span>
  {/if}
</Page>

{#snippet kpi(label: string, value: string | undefined, lead = false, hint?: string)}
  <div class="kpi" title={value === undefined ? (hint ?? "") : ""}>
    <span class="t-meta c-muted">{label}</span>
    <span class="fig" style="font-size:{lead ? 28 : 21}px;font-weight:{lead ? 700 : 500};color:{value === undefined ? 'var(--faint)' : 'var(--text)'}">{value ?? "–"}</span>
  </div>
{/snippet}

<style>
  .acct {
    display: inline-flex; align-items: center; gap: 6px; height: 28px; padding: 0 10px; border: 0; border-radius: 7px;
    background: transparent; color: var(--muted); font-size: var(--t-body); white-space: nowrap;
  }
  .acct.on { background: var(--active); color: var(--text); font-weight: 600; }
  .kpis { display: flex; height: 76px; background: var(--sheet); border: 1px solid var(--border); border-radius: 10px; }
  .kpi { flex: 1; display: flex; flex-direction: column; justify-content: center; gap: 4px; padding: 0 18px; min-width: 0; }
  .vr { width: 1px; background: var(--border); }
  .split { display: flex; gap: 16px; align-items: flex-start; }
  .grow { flex: 1; }
  .side { width: 300px; flex: none; display: flex; flex-direction: column; gap: 16px; }
  .empty { min-height: 120px; display: flex; align-items: center; justify-content: center; text-align: center; }
</style>
