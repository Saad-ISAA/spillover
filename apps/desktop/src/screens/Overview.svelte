<script lang="ts">
  // The screen's question: which account has room, and is any of them about to run out?
  import { app } from "../lib/app.svelte";
  import { fmt, identityIndex, outlookSentence, outlookTag, toneVar, urgent, windowOf } from "../lib/fmt";
  import type { Account, Tone, WindowKind } from "../lib/types";
  import Page from "../components/Page.svelte";
  import Monogram from "../components/Monogram.svelte";
  import Pill from "../components/Pill.svelte";
  import LoadArc from "../components/LoadArc.svelte";
  import MeterBar from "../components/MeterBar.svelte";
  import Segmented from "../components/Segmented.svelte";
  import SectionHeader from "../components/SectionHeader.svelte";
  import Notice from "../components/Notice.svelte";
  import PaceChart from "../charts/PaceChart.svelte";
  import WeekStrip from "../charts/WeekStrip.svelte";
  import ResumePanel from "./ResumePanel.svelte";
  import StatusDot from "../components/StatusDot.svelte";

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
  const dgTone = $derived<Tone>(!dg?.gatewayInstalled ? "warning" : dg.gatewayRunning ? "positive" : "negative");
  const dgStatus = $derived(!dg?.gatewayInstalled ? "not installed" : dg.gatewayRunning ? "running" : "stopped");
  const stale = $derived(app.staleSessions.length);
  const sessionsCount = $derived(app.state?.sessions.length ?? 0);
</script>

<Page title="Overview" {subtitle} tone={finding?.tone ?? "neutral"} dismiss={finding ? () => app.dismissFinding(finding.key) : undefined}>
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
        <span class="t-meta c-faint">Ranked by each account's fullest limit. Assign new work to the top one.</span>
      </div>
      <div class="panel">
        <SectionHeader title="Running now" large>
          {#snippet trailing()}<button class="btn-link" onclick={() => (app.section = "sessions")}>View</button>{/snippet}
        </SectionHeader>
        <div class="row" style="align-items:baseline;gap:6px">
          <span class="fig" style="font-size:26px;font-weight:600">{sessionsCount}</span>
          <span class="t-body c-muted">{sessionsCount === 1 ? "Claude session" : "Claude sessions"}</span>
        </div>
        {#if stale > 0}
          <Notice icon="cycle" tone="warning" text="{fmt.plural(stale, 'chat')} on an old account. Move it under Sessions." />
        {:else if sessionsCount > 0}
          <span class="t-meta c-muted">All on the account their folder is assigned to.</span>
        {/if}
      </div>
    </div>
  </div>

  {#if dg && dg.providers.length > 0}
    <div class="panel col" style="padding:16px;gap:12px">
      <SectionHeader title="Delegates" large>
        {#snippet trailing()}<button class="btn-quiet" onclick={() => (app.section = "delegates")}>Open</button>{/snippet}
      </SectionHeader>
      <div class="row" style="gap:24px;align-items:flex-start">
        <div class="row" style="gap:6px;align-items:center"><StatusDot tone={dgTone} /><span class="t-body">Gateway {dgStatus}</span></div>
        <div class="col" style="gap:1px"><span class="t-strong">{dg.usageToday.requests}</span><span class="t-meta c-faint">Requests today</span></div>
        <div class="col" style="gap:1px"><span class="t-strong">{fmt.tokens(dg.usage7Days.inputTokens + dg.usage7Days.outputTokens)}</span><span class="t-meta c-faint">Tokens, 7 days</span></div>
      </div>
      <div style="height:1px;background:var(--rule)"></div>
      <div class="row" style="gap:16px">
        {#each dg.tiers as t (t.tier)}
          <div class="col" style="gap:2px;flex:1;min-width:0">
            <span class="t-meta c-muted">{t.title}</span>
            <span class="t-body truncate">{t.currentModel ?? "Not set"}</span>
          </div>
        {/each}
      </div>
    </div>
  {/if}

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
  .faces { display: grid; gap: 16px; }
  .face { position: relative; border: 0; padding: 0; background: transparent; text-align: left; border-radius: 10px; }
  .face-bg { position: absolute; inset: 0; border-radius: 10px; }
  .face:hover .face-bg { opacity: 0.6 !important; }
  .face-body { position: relative; padding: 14px; display: flex; flex-direction: column; gap: 12px; border: 1px solid var(--border); border-radius: 10px; height: 100%; }
  .gauges { display: flex; }
  .gauge { flex: 1; display: flex; flex-direction: column; align-items: center; gap: 6px; }
  .split { display: flex; gap: 16px; align-items: flex-start; }
  .pace { flex: 1; }
  .side { width: 300px; flex: none; display: flex; flex-direction: column; gap: 16px; }
  .facts { display: flex; background: var(--raised); border-radius: 8px; padding: 10px 0; }
  .fact { flex: 1; display: flex; flex-direction: column; gap: 2px; padding: 0 14px; white-space: nowrap; min-width: 0; }
  .vr { width: 1px; height: 30px; background: var(--border); align-self: center; }
  .empty { min-height: 210px; display: flex; align-items: center; justify-content: center; text-align: center; }
</style>
