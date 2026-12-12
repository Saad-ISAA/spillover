<script lang="ts">
  // Usage: Claude tokens from this machine's session logs and the limits Claude reported, for all
  // accounts or one; and the work delegated to other providers, by model.
  import { app } from "../lib/app.svelte";
  import { fmt, identityIndex } from "../lib/fmt";
  import type { DelegateUsageRow, UsageSummary, WindowKind } from "../lib/types";
  import {
    OTHER, dayKey, delegateMatrix, lastDays, mergeNamed, modelColor, modelKey, modelLabel, modelOrder, rowTokens, seriesKeys,
  } from "../lib/series";
  import Page from "../components/Page.svelte";
  import Monogram from "../components/Monogram.svelte";
  import Segmented from "../components/Segmented.svelte";
  import Switch from "../components/Switch.svelte";
  import Tabs from "../components/Tabs.svelte";
  import FilterRow from "../components/FilterRow.svelte";
  import StatTile from "../components/StatTile.svelte";
  import ChartCard from "../components/ChartCard.svelte";
  import StatusDot from "../components/StatusDot.svelte";
  import StackedBars, { type StackSeries } from "../charts/StackedBars.svelte";
  import RankedBars from "../charts/RankedBars.svelte";
  import ShareBar from "../charts/ShareBar.svelte";
  import LimitHistoryChart from "../charts/LimitHistoryChart.svelte";

  type Tab = "claude" | "delegated";
  const tab = $derived(app.tab("usage", "claude") as Tab);

  /** undefined: all accounts. */
  let profileId = $state<string | undefined>(undefined);
  let historyKind = $state<WindowKind>("seven_day");
  const profile = $derived(app.account(profileId));
  const machine = $derived(app.platform === "linux" ? "this computer's" : "this Mac's");
  const color = (id: string) => `var(--chart-id${identityIndex(app.accounts, id)})`;

  function setDays(d: number) {
    app.reportDays = d;
    void app.scanUsage();
  }

  // MARK: Claude

  const days = $derived(lastDays(app.now, app.reportDays));
  const today = $derived(dayKey(app.now));
  const reports = $derived(
    (profile ? [profile] : app.accounts).map((a) => app.usage[a.id]).filter((r): r is UsageSummary => !!r && r.days === app.reportDays),
  );
  const loaded = $derived(reports.length > 0 || (!app.scanning && Object.keys(app.usage).length > 0));
  const scoped = $derived(profile ? [profile] : app.accounts);
  const perAccount = $derived(scoped.map((a) => {
    const byDay = new Map((app.usage[a.id]?.byDay ?? []).map((x) => [x.date, x.tokens]));
    return days.map((d) => byDay.get(d) ?? 0);
  }));
  const claudeSeries = $derived<StackSeries[]>(scoped.map((a) => ({ id: a.id, label: a.name, color: color(a.id) })));
  const claudeMatrix = $derived(days.map((_, i) => perAccount.map((col) => col[i])));
  const daily = $derived(days.map((_, i) => perAccount.reduce((s, col) => s + col[i], 0)));
  const total = $derived.by(() => {
    const t = { total: 0, output: 0, cacheRead: 0, messages: 0 };
    for (const r of reports) { t.total += r.total.total; t.output += r.total.output; t.cacheRead += r.total.cacheRead; t.messages += r.total.messages; }
    return t;
  });
  const cost = $derived.by(() => {
    const priced = reports.filter((r) => r.costUSD !== undefined);
    if (!priced.length) return undefined;
    return { usd: priced.reduce((s, r) => s + (r.costUSD ?? 0), 0), partial: priced.length < reports.length || reports.some((r) => r.unpricedModels.length > 0) };
  });
  const byModel = $derived(mergeNamed(reports.map((r) => r.byModel)));
  const byFolder = $derived(mergeNamed(reports.map((r) => r.byFolder)));

  // MARK: Delegated

  const dg = $derived(app.state?.delegate);
  const delegatesOn = $derived((dg?.providers.length ?? 0) > 0);
  const allRows = $derived(app.delegateRows ?? []);
  const order = $derived(modelOrder(allRows));
  const since = $derived(days[0]);
  const rows = $derived(allRows.filter((r) => r.day >= since && r.day <= today));
  const keys = $derived(seriesKeys(order, rows));
  const dgSeries = $derived<StackSeries[]>(keys.map((k) => ({ id: k, label: modelLabel(k), color: modelColor(order, k) })));
  const dgMatrix = $derived(delegateMatrix(rows, days, keys, order));
  const dgTotals = $derived.by(() => {
    const t = { requests: 0, failures: 0, input: 0, output: 0 };
    for (const r of rows) { t.requests += r.requests; t.failures += r.failures; t.input += r.inputTokens; t.output += r.outputTokens; }
    return t;
  });
  const dgByModel = $derived.by(() => {
    const m = new Map<string, { tokens: number; requests: number }>();
    for (const r of rows) {
      const x = m.get(r.model) ?? { tokens: 0, requests: 0 };
      x.tokens += rowTokens(r);
      x.requests += r.requests;
      m.set(r.model, x);
    }
    return [...m.entries()].sort((a, b) => b[1].tokens - a[1].tokens || a[0].localeCompare(b[0]));
  });
  const failedPct = $derived(dgTotals.requests ? Math.round((dgTotals.failures / dgTotals.requests) * 100) : 0);
  let showTable = $state(false);
  const tableRows = $derived([...rows].sort((a, b) => (a.day === b.day ? rowTokens(b) - rowTokens(a) : a.day < b.day ? 1 : -1)));
  const health = (m: string) => dg?.modelHealth.find((h) => h.model === m);
  const dayText = (iso: string) => (iso === today ? "Today" : new Intl.DateTimeFormat(undefined, { weekday: "short", day: "numeric", month: "short" }).format(new Date(`${iso}T00:00:00`)));
  const rowKey = (r: DelegateUsageRow) => `${r.day}|${r.model}`;
</script>

<Page title="Usage" subtitle="Tokens from {machine} session logs and the limits Claude reported, plus work delegated to other providers.">
  {#snippet actions()}
    <button class="btn-quiet" disabled={app.scanning} onclick={() => app.scanUsage()}>{app.scanning ? "Scanning…" : "Rescan logs"}</button>
  {/snippet}

  <Tabs label="Usage" options={[{ value: "claude", title: "Claude" }, { value: "delegated", title: "Delegated" }]} value={tab}
    onchange={(v) => (app.tabs.usage = v)} />

  {#if tab === "claude"}
    <FilterRow>
      {#snippet scope()}
        <button class="acct" class:on={!profile} onclick={() => (profileId = undefined)}>All accounts</button>
        {#each app.accounts as a (a.id)}
          <button class="acct" class:on={a.id === profile?.id} onclick={() => (profileId = a.id)}>
            <Monogram id={a.id} size={16} />
            <span>{a.name}</span>
          </button>
        {/each}
      {/snippet}
      {#snippet range()}<Segmented options={rangeOptions()} value={app.reportDays} onchange={setDays} />{/snippet}
    </FilterRow>

    <div class="kpis five">
      <StatTile label="Tokens" loading={!loaded} value={fmt.tokens(total.total)} spark={daily} sub="last {app.reportDays} days" />
      <StatTile label="Replies" loading={!loaded} value={total.messages.toLocaleString()} />
      <StatTile label="Output" loading={!loaded} value={fmt.tokens(total.output)} />
      <StatTile label="Cache read" loading={!loaded} value={fmt.tokens(total.cacheRead)} />
      {#if cost}
        <StatTile label="Est. cost" loading={!loaded} value="${cost.usd.toFixed(2)}{cost.partial ? '+' : ''}"
          sub={cost.partial ? "Some models have no price" : undefined} />
      {:else}
        <StatTile label="Est. cost" loading={!loaded} value="—" sub="Add prices in ~/.spillover/prices.json"
          title="Add prices in ~/.spillover/prices.json to see an estimate" />
      {/if}
    </div>

    <div class="split">
      <div class="main">
        <ChartCard title="Tokens per day">
          {#if !loaded}
            <div class="empty t-body c-muted" style="min-height:268px">Reading session logs…</div>
          {:else if total.messages === 0}
            <div class="empty t-body c-muted" style="min-height:268px">No Claude replies {profile ? "in this account " : ""}in the last {app.reportDays} days.</div>
          {:else}
            <StackedBars {days} series={claudeSeries} matrix={claudeMatrix} {today} height={268}
              label={profile ? `Tokens per day for ${profile.name}` : "Tokens per day by account"} />
          {/if}
        </ChartCard>
        <ChartCard title="Limit over the last 7 days"
          footnote={profile ? "Drops to zero are resets. Limits come from Claude Code's statusline, so a quiet account's reading can be old." : undefined}>
          {#snippet trailing()}
            {#if profile}
              <Segmented options={[{ value: "seven_day", title: "Weekly" }, { value: "five_hour", title: "Session" }]} value={historyKind} onchange={(v) => (historyKind = v as WindowKind)} />
            {/if}
          {/snippet}
          {#if profile}
            <LimitHistoryChart points={profile.history} kind={historyKind} now={app.now} height={170} />
          {:else}
            <div class="note t-body c-muted">Pick an account to see its limit history.</div>
          {/if}
        </ChartCard>
      </div>
      <div class="side">
        {#if !profile && app.accounts.length > 1}
          <ChartCard title="Share by account">
            <ShareBar parts={app.accounts.map((a) => ({ id: a.id, label: a.name, color: color(a.id), value: app.usage[a.id]?.total.total ?? 0 }))} />
          </ChartCard>
        {/if}
        <ChartCard title="By model">
          <RankedBars rows={byModel.map((m) => ({ id: m.name, label: m.name, value: m.tokens }))} empty="No models yet." />
        </ChartCard>
        <ChartCard title="Top folders">
          <RankedBars rows={byFolder.map((m) => ({ id: m.name, label: fmt.folderName(m.name), detail: fmt.parentFolder(m.name), value: m.tokens }))} empty="No folders yet." />
        </ChartCard>
      </div>
    </div>

    <div class="panel settings">
      {#each profile ? [profile] : app.accounts as a (a.id)}
        <label class="row" style="gap:10px" title="Limits are checked every few minutes anyway. This also records them after every reply in terminal chats, through Claude's statusline; your own statusline keeps working.">
          {#if !profile}<Monogram id={a.id} size={16} />{/if}
          <span class="t-body" style="flex:1">Live limits in Terminal chats{profile ? "" : ` · ${a.name}`}</span>
          <Switch checked={a.statusline} label="Live limits in Terminal chats for {a.name}" onchange={(on) => app.setStatusline(a.id, on)} />
        </label>
      {/each}
      <span class="t-meta c-faint">Message content is never read. Costs appear only when prices are set in ~/.spillover/prices.json.</span>
    </div>
  {:else if !delegatesOn}
    <div class="panel col empty-state">
      <span class="t-body c-muted">Delegates run bounded work on models from other providers, so it does not count against your Claude limits. Add a provider to start.</span>
      <div><button class="btn-primary" onclick={() => (app.section = "delegates")}>Set up delegates</button></div>
    </div>
  {:else}
    <FilterRow>
      {#snippet range()}<Segmented options={rangeOptions()} value={app.reportDays} onchange={setDays} />{/snippet}
    </FilterRow>

    <div class="kpis">
      <StatTile label="Requests" loading={app.delegateRows === undefined} value={dgTotals.requests.toLocaleString()} sub="last {app.reportDays} days" />
      <StatTile label="Tokens" loading={app.delegateRows === undefined} value={fmt.tokens(dgTotals.input + dgTotals.output)}
        sub="in {fmt.tokens(dgTotals.input)} / out {fmt.tokens(dgTotals.output)}" />
      <StatTile label="Failed" loading={app.delegateRows === undefined} value={String(dgTotals.failures)}
        valueTone={dgTotals.failures > 0 ? "negative" : "neutral"}
        sub={dgTotals.failures > 0 ? `${failedPct}% of requests` : "None failed"}
        subTone={dgTotals.failures > 0 ? "negative" : "neutral"} subIcon={dgTotals.failures > 0 ? "failure" : "success"} />
      <StatTile label="Models used" loading={app.delegateRows === undefined} value={String(dgByModel.length)}
        sub={dgByModel.length ? `Busiest: ${dgByModel[0][0]}` : "None yet"} />
    </div>

    <div class="split">
      <ChartCard title="Tokens per day" grow footnote="Delegated tokens ran on other providers and did not count against Claude limits.">
        {#if app.delegateRows === undefined}
          <div class="empty t-body c-muted" style="min-height:268px">Reading delegated requests…</div>
        {:else if rows.length === 0}
          <div class="empty t-body c-muted" style="min-height:268px">No delegated requests in the last {app.reportDays} days.</div>
        {:else}
          <StackedBars {days} series={dgSeries} matrix={dgMatrix} {today} height={268} label="Delegated tokens per day by model" />
        {/if}
      </ChartCard>
      <div class="side">
        <ChartCard title="By model">
          <RankedBars empty="No requests yet."
            rows={dgByModel.map(([m, x]) => ({ id: m, label: m, value: x.tokens, color: modelColor(order, modelKey(order, m)), secondary: fmt.plural(x.requests, "request") }))} />
        </ChartCard>
        <ChartCard title="Tiers now">
          {#snippet trailing()}<button class="btn-link" onclick={() => { app.tabs.delegates = "routing"; app.section = "delegates"; }}>Change in Delegates</button>{/snippet}
          <div class="col" style="gap:8px">
            {#each dg?.tiers ?? [] as t (t.tier)}
              {@const h = t.currentModel ? health(t.currentModel) : undefined}
              <div class="row" style="gap:8px;min-width:0">
                <span class="t-body c-muted" style="width:70px;flex:none">{t.title}</span>
                <span title={!h ? "Not checked yet" : h.ok ? "Answering" : "Not answering"}><StatusDot tone={!h ? "neutral" : h.ok ? "positive" : "negative"} /></span>
                <span class="t-body truncate">{t.currentModel ?? "None"}</span>
              </div>
            {/each}
          </div>
        </ChartCard>
      </div>
    </div>

    {@const made = dg?.media?.usage7Days ?? []}
    {#if made.length || dg?.media?.image.length || dg?.media?.video.length}
      {@const images = made.filter((m) => m.kind === "image").reduce((n, m) => n + m.made, 0)}
      {@const videos = made.filter((m) => m.kind === "video").reduce((n, m) => n + m.made, 0)}
      <ChartCard title="Images and video, last 7 days">
        {#snippet trailing()}<button class="btn-link" onclick={() => { app.tabs.delegates = "media"; app.section = "delegates"; }}>Change in Delegates</button>{/snippet}
        {#if made.length === 0}
          <span class="t-body c-muted">None made in the last 7 days.</span>
        {:else}
          <div class="col" style="gap:10px">
            <span class="t-body c-muted">{fmt.plural(images, "image")} and {fmt.plural(videos, "video")} made off your Claude limits.</span>
            <table class="usage">
              <thead><tr><th>Model</th><th>Kind</th><th>Made</th><th>Failed</th><th>Time each</th></tr></thead>
              <tbody>
                {#each made as m (m.kind + m.model)}
                  <tr>
                    <td class="model"><span class="truncate">{m.model}</span></td>
                    <td>{m.kind === "image" ? "Image" : "Video"}</td>
                    <td>{m.made}</td>
                    <td style:color={m.failures > 0 ? "var(--negative)" : undefined}>{m.failures}</td>
                    <td>{m.runs > m.failures ? `${Math.round(m.generationSeconds / Math.max(1, m.runs))}s` : "–"}</td>
                  </tr>
                {/each}
              </tbody>
            </table>
          </div>
        {/if}
      </ChartCard>
    {/if}

    {#if rows.length > 0}
      <div class="panel col" style="gap:10px">
        <button class="disclose" aria-expanded={showTable} onclick={() => (showTable = !showTable)}>{showTable ? "▾" : "▸"} {showTable ? "Hide table" : "Show table"}</button>
        {#if showTable}
          <table class="usage">
            <thead><tr><th>Day</th><th>Model</th><th>Requests</th><th>Failed</th><th>In</th><th>Out</th></tr></thead>
            <tbody>
              {#each tableRows as r (rowKey(r))}
                <tr>
                  <td>{dayText(r.day)}</td>
                  <td class="model"><span class="sw" style="background:{modelColor(order, modelKey(order, r.model))}"></span><span class="truncate">{r.model}</span>{#if modelKey(order, r.model) === OTHER}<span class="c-faint"> (Other)</span>{/if}</td>
                  <td>{r.requests}</td>
                  <td style:color={r.failures > 0 ? "var(--negative)" : undefined}>{r.failures}</td>
                  <td>{fmt.tokens(r.inputTokens)}</td>
                  <td>{fmt.tokens(r.outputTokens)}</td>
                </tr>
              {/each}
            </tbody>
          </table>
        {/if}
      </div>
    {/if}
  {/if}
</Page>

<script lang="ts" module>
  const rangeOptions = () => [{ value: 7, title: "7 days" }, { value: 14, title: "14 days" }, { value: 30, title: "30 days" }];
</script>

<style>
  .acct {
    display: inline-flex; align-items: center; gap: 6px; height: 28px; padding: 0 10px; border: 0; border-radius: 7px;
    background: transparent; color: var(--muted); font-size: var(--t-body); white-space: nowrap;
  }
  .acct:hover { color: var(--text); }
  .acct.on { background: var(--active); color: var(--text); font-weight: 600; }
  .kpis { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 12px; }
  .kpis.five { grid-template-columns: repeat(5, minmax(0, 1fr)); }
  .split { display: flex; gap: 16px; align-items: flex-start; }
  .main { flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 16px; }
  .side { width: 300px; flex: none; display: flex; flex-direction: column; gap: 16px; }
  .empty { display: flex; align-items: center; justify-content: center; text-align: center; }
  .note { min-height: 64px; display: flex; align-items: center; }
  .settings { gap: 10px; }
  .empty-state { gap: 12px; padding: 20px; }
  .disclose { align-self: flex-start; background: none; border: 0; padding: 0; color: var(--data); font-size: var(--t-meta); font-weight: 500; }
  .usage { width: 100%; border-collapse: collapse; font-size: var(--t-body); font-variant-numeric: tabular-nums; }
  .usage th { text-align: right; font-size: var(--t-meta); font-weight: 600; color: var(--muted); padding: 0 0 6px 18px; }
  .usage td { text-align: right; padding: 4px 0 4px 18px; border-top: 1px solid var(--rule); }
  .usage th:nth-child(-n + 2), .usage td:nth-child(-n + 2) { text-align: left; }
  .usage th:first-child, .usage td:first-child { padding-left: 0; white-space: nowrap; }
  .model { max-width: 320px; }
  .model > * { vertical-align: middle; }
  .model .truncate { display: inline-block; max-width: 260px; }
  .sw { display: inline-block; width: 8px; height: 8px; border-radius: 2px; margin-right: 7px; }
</style>
