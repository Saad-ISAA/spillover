<script lang="ts">
  // The screen's question: which account has room, and is any of them about to run out?
  import { app } from "../lib/app.svelte";
  import { fmt, identityIndex, outlookSentence, outlookTag, toneVar, urgent, windowOf } from "../lib/fmt";
  import { change, changeText, dayKey, lastDays, periods, rowTokens } from "../lib/series";
  import type { Account, Tone, WindowKind } from "../lib/types";
  import Page from "../components/Page.svelte";
  import Monogram from "../components/Monogram.svelte";
  import Pill from "../components/Pill.svelte";
  import LoadArc from "../components/LoadArc.svelte";
  import MeterBar from "../components/MeterBar.svelte";
  import Segmented from "../components/Segmented.svelte";
  import SectionHeader from "../components/SectionHeader.svelte";
  import StatTile from "../components/StatTile.svelte";
  import ChartCard from "../components/ChartCard.svelte";
  import StackedBars, { type StackSeries } from "../charts/StackedBars.svelte";
  import PaceChart from "../charts/PaceChart.svelte";
  import WeekStrip from "../charts/WeekStrip.svelte";
  import ResumePanel from "./ResumePanel.svelte";

  let chartKind = $state<WindowKind>("seven_day");
  const identity = (id: string) => identityIndex(app.accounts, id);

  const finding = $derived.by(() => {
    const f = app.state?.finding;
    if (!f || f.key === app.dismissedFinding) return undefined;
    const a = app.account(f.profileId);
    const fc = windowOf(a, f.kind)?.forecast;
    if (!a || !fc) return undefined;
    const s = outlookSentence(fc, f.kind, app.now);
    return { key: f.key, text: `${a.name}: ${s.text.slice(0, 1).toLowerCase()}${s.text.slice(1)}`, tone: s.tone };
  });

  const subtitle = $derived.by(() => {
    if (finding) return finding.text;
    const last = app.state?.lastCapture;
    if (last) {
      const room = app.state?.finding ? "" : "Every account has room at its current pace. ";
      return `${room}Limits last reported ${fmt.relative(new Date(last), app.now)}.`;
    }
    return "Each account's limits are checked every few minutes, the way /usage does.";
  });

  let facesWidth = $state(1000);
  const columns = $derived.by(() => {
    const n = Math.max(1, app.accounts.length);
    const all = Math.min(n, 4);
    return facesWidth >= all * 190 + (all - 1) * 16 ? all : Math.min(n, 2);
  });

  const focus = $derived(app.focus);
  const w = $derived(windowOf(focus, chartKind));
  const fc = $derived(w?.forecast);
  const dg = $derived(app.state?.delegate);
  const delegatesOn = $derived((dg?.providers.length ?? 0) > 0);
  const stale = $derived(app.staleSessions.length);
  const sessionsCount = $derived(app.state?.sessions.length ?? 0);

  // The last 14 days, per account and summed, from the logs (`usage --days 14`).
  const days = $derived(lastDays(app.now, 14));
  const today = $derived(dayKey(app.now));
  const perAccount = $derived(app.accounts.map((a) => {
    const byDay = new Map((app.usage14[a.id]?.byDay ?? []).map((x) => [x.date, x.tokens]));
    return days.map((d) => byDay.get(d) ?? 0);
  }));
  const claudeDaily = $derived(days.map((_, i) => perAccount.reduce((s, col) => s + col[i], 0)));
  const usageLoaded = $derived(Object.keys(app.usage14).length > 0);
  const week = $derived(periods(claudeDaily, 7));
  const weekChange = $derived(change(week.current, week.previous));
  const delegatedDaily = $derived.by(() => {
    const byDay = new Map<string, number>();
    for (const r of app.delegateRows ?? []) byDay.set(r.day, (byDay.get(r.day) ?? 0) + rowTokens(r));
    return days.map((d) => byDay.get(d) ?? 0);
  });

  const series = $derived<StackSeries[]>([
    ...app.accounts.map((a) => ({ id: a.id, label: a.name, color: `var(--chart-id${identity(a.id)})` })),
    ...(delegatesOn ? [{ id: "delegated", label: "Delegated", color: "var(--delegated)", hatch: true }] : []),
  ]);
  const matrix = $derived(days.map((_, i) => [...perAccount.map((col) => col[i]), ...(delegatesOn ? [delegatedDaily[i]] : [])]));

  function openDelegatedUsage() {
    app.tabs.usage = "delegated";
    app.section = "usage";
  }
</script>

<Page title="Overview" {subtitle} tone={finding?.tone ?? "neutral"} dismiss={finding ? () => app.dismissFinding(finding.key) : undefined}>
  <div class="kpis">
    <StatTile label="Tokens today" loading={!usageLoaded} value={fmt.tokens(claudeDaily[claudeDaily.length - 1] ?? 0)}
      sub="All Claude accounts" spark={claudeDaily.slice(-7)} />
    <StatTile label="Tokens, 7 days" loading={!usageLoaded} value={fmt.tokens(week.current)}
      delta={weekChange === undefined ? undefined : { change: weekChange, text: `${changeText(weekChange)} vs previous 7 days` }}
      sub="across {fmt.plural(app.accounts.length, 'account')}" />
    <StatTile label="Running now" value={String(sessionsCount)} title="Open Sessions" onclick={() => (app.section = "sessions")}
      sub={stale > 0 ? `${fmt.plural(stale, "chat")} to move` : sessionsCount === 1 ? "Claude session" : "Claude sessions"}
      subTone={stale > 0 ? "warning" : "neutral"} subIcon={stale > 0 ? "warning" : undefined} />
    {#if delegatesOn && dg}
      <StatTile label="Delegated, 7 days" value={fmt.tokens(dg.usage7Days.inputTokens + dg.usage7Days.outputTokens)} title="See delegated usage"
        sub="{fmt.plural(dg.usage7Days.requests, 'request')} off your Claude limits" spark={dg.usageByDay.map((x) => x.tokens)}
        onclick={openDelegatedUsage} />
    {:else}
      <StatTile label="Delegated, 7 days" value="Not set up" small sub="Run work on other models"
        link={{ text: "Set up", onclick: () => (app.section = "delegates") }} />
    {/if}
  </div>

  <div class="faces" bind:clientWidth={facesWidth} style="grid-template-columns:repeat({columns}, minmax(190px, 1fr))">
    {#each app.accounts as a (a.id)}
      {@render face(a)}
    {/each}
  </div>

  <div class="split">
    <div class="panel pace" style="padding:20px">
      {#if focus}
        <div class="row" style="align-items:baseline">
          <span class="t-section">Pace · {focus.name}</span>
          <span class="spacer"></span>
          <Segmented options={[{ value: "seven_day", title: "This week" }, { value: "five_hour", title: "This session" }]} value={chartKind} onchange={(v) => (chartKind = v as WindowKind)} />
        </div>
        {#if w}
          {#if fc}
            {@const s = outlookSentence(fc, chartKind, app.now)}
            <span class="t-body" style="color:{s.tone === 'neutral' ? 'var(--muted)' : toneVar(s.tone)}">{s.text}</span>
            <div class="facts">
              {@render fact("Used", fmt.percent(fc.used))}
              <div class="vr"></div>
              {@render fact("Time gone", fmt.percent(fc.elapsedFraction * 100))}
              <div class="vr"></div>
              {@render fact(fc.paceDelta >= 0 ? "Ahead of pace" : "Behind pace", `${fc.paceDelta >= 0 ? "+" : "−"}${fmt.percent(Math.abs(fc.paceDelta))}`, fc.paceDelta > 10 ? "warning" : "neutral")}
              <div class="vr"></div>
              {@render fact("Resets", fmt.moment(new Date(fc.resetsAt), app.now))}
            </div>
          {/if}
          <PaceChart window={w} points={focus.history} now={app.now} height={210} />
          <span class="t-meta c-faint">Solid: used, as recorded. Dotted: an even pace to the reset. Dashed: where the current pace leads.</span>
        {:else}
          <div class="empty t-body c-muted">{focus.id in app.checkingLimits ? `Checking ${focus.name}'s limits…` : app.noLimitsText(focus.id, focus.name)}</div>
        {/if}
      {/if}
    </div>
    <div class="side">
      <div class="panel">
        <SectionHeader title="Most room first" large />
        <div class="col" style="gap:10px">
          {#each app.state?.headroom ?? [] as r (r.profileId)}
            {@const a = app.account(r.profileId)}
            <div class="row" style="gap:10px">
              <Monogram id={r.profileId} size={20} />
              <div class="col" style="flex:1;gap:3px;min-width:0">
                <div class="row">
                  <span class="t-body truncate">{a?.name}</span>
                  <span class="spacer"></span>
                  <span class="t-body tnum" style="color:{r.peak === undefined ? 'var(--faint)' : 'var(--text)'}">{r.peak === undefined ? "–" : fmt.percent(r.peak)}</span>
                </div>
                <MeterBar percent={r.peak} height={3} />
              </div>
            </div>
          {/each}
        </div>
        <span class="t-meta c-faint" style="margin-top:auto">Ranked by each account's fullest limit. Assign new work to the top one.</span>
      </div>
    </div>
  </div>

  <ChartCard title="Where the tokens went, 14 days"
    footnote={delegatesOn ? "Delegated tokens ran on other providers and did not count against Claude limits." : undefined}>
    {#snippet trailing()}<button class="btn-link" onclick={() => (app.section = "usage")}>Usage</button>{/snippet}
    {#if !usageLoaded}
      <div class="empty t-body c-muted" style="min-height:200px">Reading session logs…</div>
    {:else if matrix.every((col) => col.every((v) => v === 0))}
      <div class="empty t-body c-muted" style="min-height:200px">No tokens in the last 14 days.</div>
    {:else}
      <StackedBars {days} {series} {matrix} {today} height={200} label="Tokens per day by account" />
    {/if}
  </ChartCard>

  <ResumePanel />
</Page>

{#snippet fact(label: string, value: string, tone: Tone = "neutral")}
  <div class="fact">
    <span class="t-meta c-muted">{label}</span>
    <span class="fig" style="font-size:18px;font-weight:600;color:{tone === 'neutral' ? 'var(--text)' : toneVar(tone)}">{value}</span>
  </div>
{/snippet}

{#snippet face(a: Account)}
  {@const selected = a.id === focus?.id}
  {@const five = windowOf(a, "five_hour")}
  {@const seven = windowOf(a, "seven_day")}
  {@const u = urgent(a)}
  {@const tag = u ? outlookTag(u.forecast, u.window.kind, app.now) : undefined}
  {@const plan = app.login(a.id)?.plan}
  {@const summary = app.usage[a.id]}
  <button class="face" class:selected onclick={() => (app.focusedProfileId = a.id)}>
    <div class="face-bg" style="background:var(--id{identity(a.id)}-tint);opacity:{selected ? 0.6 : 0.38}"></div>
    <div class="face-body" style={selected ? `border-color:color-mix(in srgb, var(--id${identity(a.id)}-ink) 70%, transparent);border-width:1.5px` : ""}>
      <div class="row" style="gap:8px">
        <Monogram id={a.id} size={22} />
        <span class="t-strong truncate" style="flex:1">{a.name}</span>
        {#if tag}
          <Pill text={tag.text} tone={tag.tone} title={u ? outlookSentence(u.forecast, u.window.kind, app.now).text : ""} />
        {:else if plan}
          <Pill text={plan} />
        {/if}
      </div>
      <div class="gauges">
        {@render gauge(a, five, "session")}
        {@render gauge(a, seven, "week")}
      </div>
      <div class="row" style="align-items:flex-end">
        <WeekStrip {summary} height={16} />
        <span class="spacer"></span>
        <div class="col" style="align-items:flex-end">
          <span class="fig" style="font-size:14px;font-weight:600">{summary ? fmt.tokens(summary.week.reduce((s, d) => s + d.tokens, 0)) : "–"}</span>
          <span class="t-meta c-faint">tokens, 7d</span>
        </div>
      </div>
    </div>
  </button>
{/snippet}

{#snippet gauge(a: Account, win: any, caption: string)}
  {@const r = fmt.reset(win, app.now, app.limitsHint(a.id))}
  <div class="gauge">
    <LoadArc percent={win?.used} paceFraction={win?.forecast?.elapsedFraction} size={64} lineWidth={6} {caption} />
    <div class="col" style="align-items:center">
      <span class="fig" style="font-size:14px;font-weight:500;color:{r.value === '–' ? 'var(--faint)' : 'var(--text)'}">{r.value}</span>
      <span class="t-meta c-faint">{r.caption}</span>
    </div>
  </div>
{/snippet}

<style>
  .kpis { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 12px; }
  .faces { display: grid; gap: 16px; align-items: stretch; }
  .face { position: relative; border: 0; padding: 0; background: transparent; text-align: left; border-radius: 10px; }
  .face-bg { position: absolute; inset: 0; border-radius: 10px; }
  .face:hover .face-bg { opacity: 0.6 !important; }
  .face-body { position: relative; padding: 14px; display: flex; flex-direction: column; gap: 12px; border: 1px solid var(--border); border-radius: 10px; height: 100%; }
  .gauges { display: flex; }
  .gauge { flex: 1; display: flex; flex-direction: column; align-items: center; gap: 6px; }
  .split { display: flex; gap: 16px; align-items: stretch; }
  .pace { flex: 1; }
  .side { width: 300px; flex: none; display: flex; flex-direction: column; gap: 16px; }
  .side > :global(.panel) { flex: 1; }
  .facts { display: flex; background: var(--raised); border-radius: 8px; padding: 10px 0; }
  .fact { flex: 1; display: flex; flex-direction: column; gap: 2px; padding: 0 14px; white-space: nowrap; min-width: 0; }
  .vr { width: 1px; height: 30px; background: var(--border); align-self: center; }
  .empty { min-height: 210px; display: flex; align-items: center; justify-content: center; text-align: center; }
</style>
