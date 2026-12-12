<script lang="ts">
  // Delegates: bounded work handed to models on other providers, through a local gateway, so it
  // runs off the Claude limits. Keys go to an owner-only file and are never shown again.
  import { onMount } from "svelte";
  import { app } from "../lib/app.svelte";
  import { fmt } from "../lib/fmt";
  import type { DelegateClaude, DelegateFrequency, DelegateModelHealth, DelegateProvider, DelegateTier } from "../lib/types";
  import Page from "../components/Page.svelte";
  import Pill from "../components/Pill.svelte";
  import Notice from "../components/Notice.svelte";
  import Switch from "../components/Switch.svelte";
  import Segmented from "../components/Segmented.svelte";
  import SectionHeader from "../components/SectionHeader.svelte";
  import StatusDot from "../components/StatusDot.svelte";
  import Dropdown, { action, note } from "../components/Dropdown.svelte";

  const d = $derived(app.state?.delegate);
  const providers = $derived(d?.providers ?? []);
  const models = $derived(d?.models ?? []);

  let busy = $state<string | undefined>(undefined);
  let checkResult = $state<string | undefined>(undefined);
  let name = $state("");
  let kind = $state<"openai" | "anthropic">("openai");
  let address = $state("");
  let modelsText = $state("");
  let keying = $state<string | undefined>(undefined);
  let key = $state("");
  let editing = $state<string | undefined>(undefined);
  let editText = $state("");

    const kindTitle = (k: string) => (k === "openai" ? "OpenAI-compatible" : "Anthropic-compatible");
  const parse = (t: string) => t.split(",").map((m) => m.trim()).filter(Boolean);

  async function run(args: string[], done?: string, working?: string, stdin?: string) {
    busy = working;
    try {
      return await app.delegate(args, done, stdin);
    } finally {
      busy = undefined;
    }
  }

  // Checks every tier model, which takes about a round trip each, and shows the count in the tile.
  let checking = $state(false);
  async function checkModels(silent = false) {
    if (checking) return;
    checking = true;
    if (!silent) checkResult = undefined;
    try {
      const out = await app.delegate(["gateway", "check", "--json"]);
      if (out === undefined) {
        if (!silent) checkResult = "Check failed";
        return;
      }
      try {
        const r = Object.values(JSON.parse(out) as Record<string, { ok: boolean }>);
        checkResult = `${r.filter((x) => x.ok).length} of ${r.length} models answering`;
      } catch {
        checkResult = "Checked";
      }
    } finally {
      checking = false;
    }
  }

  const HALF_HOUR = 30 * 60;
  const lastChecked = () => Math.max(0, ...(d?.modelHealth ?? []).map((h) => h.checkedAt));
  const canAutoCheck = () => !!d?.gatewayRunning && busy === undefined && !checking;
  onMount(() => {
    // Once soon after the page appears when nothing was checked lately, then every 30 minutes.
    const first = setTimeout(() => {
      if (canAutoCheck() && Date.now() / 1000 - lastChecked() > HALF_HOUR) void checkModels(true);
    }, 3000);
    const every = setInterval(() => { if (canAutoCheck()) void checkModels(true); }, HALF_HOUR * 1000);
    return () => { clearTimeout(first); clearInterval(every); };
  });

  const health = (m: string): DelegateModelHealth | undefined => d?.modelHealth?.find((h) => h.model === m);
  const clock = (sec: number) => new Date(sec * 1000).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  function healthTip(m: string) {
    const h = health(m);
    if (!h) return "Not checked yet";
    if (h.ok) return `Answering, checked ${clock(h.checkedAt)}`;
    return `Not answering${h.answeredBy ? ` (the gateway used ${h.answeredBy} instead)` : ""}, checked ${clock(h.checkedAt)}`;
  }
  const healthTone = (m: string) => { const h = health(m); return !h ? "grey" : h.ok ? "ok" : "bad"; };

  async function saveKey(p: DelegateProvider) {
    const k = key;
    key = "";
    keying = undefined;
    if (!k.trim()) return;
    await run(["key", p.name], `Key saved for ${p.name}.`, undefined, k);
  }

  async function saveModels(p: DelegateProvider) {
    const list = parse(editText);
    editing = undefined;
    await run(["provider", "models", p.name, list.join(",")], `Models updated for ${p.name}.`);
  }

  async function add() {
    const n = name.trim(), a = address.trim();
    if (!n || !a) return;
    const args = ["provider", "add", n, kind, a];
    if (modelsText.trim()) args.push("--models", parse(modelsText).join(","));
    name = "";
    address = "";
    modelsText = "";
    adding = false;
    await run(args, `Added ${n}. Set its key next.`);
  }

  function preset() {
    kind = "openai";
    address = "https://dashscope-intl.aliyuncs.com/compatible-mode/v1";
    if (!name.trim()) name = "model-studio";
  }

  const standard = $derived(d?.tiers.find((t) => t.tier === "standard"));
  const gatewayTone = $derived(!d?.gatewayInstalled ? "warning" : d.gatewayRunning ? "positive" : "negative");
  const gatewayWord = $derived(!d?.gatewayInstalled ? "Not installed" : d.gatewayRunning ? "Running" : "Stopped");
  const tokens7 = $derived((d?.usage7Days.inputTokens ?? 0) + (d?.usage7Days.outputTokens ?? 0));
  const frequency = $derived<DelegateFrequency>(d?.frequency ?? "balanced");
  const frequencyHelp: Record<DelegateFrequency, string> = {
    rarely: "Only for large, clearly bounded jobs.",
    balanced: "For bulk reading, first-pass reviews and drafts.",
    often: "Whenever a chunk of work can be handed off.",
  };
  const claudeChoices: DelegateClaude[] = ["haiku", "sonnet", "opus"];
  const cap = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);
  const days = $derived(d?.usageByDay ?? []);
  const peak = $derived(Math.max(1, ...days.map((x) => x.requests)));

  let adding = $state(false);
  let showPreview = $state(false);

  const tier = (t: DelegateTier, rest: string[], done: string) => run(["tier", t.tier, ...rest], done);
  const csv = (l: string[]) => l.join(",");
  // Standard always has a list; Quick and Heavy have their own only when theirs is not empty.
  const dayList = (t: DelegateTier) => (t.tier === "standard" && t.models.length === 0 && d?.defaultModel ? [d.defaultModel] : t.models);
  const usesStandard = (t: DelegateTier) => t.tier !== "standard" && t.models.length === 0;
  const setDay = (t: DelegateTier, list: string[], done: string) =>
    list.length === 0 && t.tier !== "standard" ? tier(t, ["standard"], `${t.title} now follows Standard.`) : tier(t, [csv(list)], done);
  const setNight = (t: DelegateTier, list: string[], done: string) =>
    tier(t, ["--night", list.length ? csv(list) : "none"], done);
  const move = (l: string[], i: number, by: number) => {
    const c = [...l];
    [c[i], c[i + by]] = [c[i + by], c[i]];
    return c;
  };
  const setClaude = (t: DelegateTier, c: DelegateClaude | undefined) =>
    tier(t, ["--claude", c ?? "none"], c ? `${t.title} can use a ${cap(c)} subagent.` : `No Claude subagent for ${t.title}.`);
</script>

{#snippet modelList(t: DelegateTier, night: boolean)}
  {@const own = t.tier === "standard" || t.models.length > 0}
  {@const list = night ? t.nightModels : usesStandard(t) ? (standard ? dayList(standard) : []) : dayList(t)}
  {@const grey = night ? !own : usesStandard(t)}
  {@const off = night && !own}
  <div class="col" style="gap:3px;min-width:0" style:opacity={grey ? 0.55 : 1}>
    <span class="t-meta c-faint">{night ? "At night" : "By day"}</span>
    <div class="row" style="gap:6px;flex-wrap:wrap;align-items:center">
      {#each list as m, i (m)}
        <span class="mchip" title={healthTip(m)}>
          <span class="hdot {healthTone(m)}"></span>
          <span class="mname">{m}</span>
          {#if !grey}
            <button class="mbtn" aria-label="Move {m} earlier" disabled={i === 0 || busy !== undefined}
              onclick={() => (night ? setNight(t, move(list, i, -1), `Night order changed for ${t.title}.`) : setDay(t, move(list, i, -1), `Order changed for ${t.title}.`))}>‹</button>
            <button class="mbtn" aria-label="Move {m} later" disabled={i === list.length - 1 || busy !== undefined}
              onclick={() => (night ? setNight(t, move(list, i, 1), `Night order changed for ${t.title}.`) : setDay(t, move(list, i, 1), `Order changed for ${t.title}.`))}>›</button>
            <button class="mbtn" aria-label="Remove {m}" disabled={busy !== undefined || (!night && t.tier === "standard" && list.length <= 1)}
              onclick={() => (night ? setNight(t, list.filter((x) => x !== m), `${m} removed from ${t.title} at night.`) : setDay(t, list.filter((x) => x !== m), `${m} removed from ${t.title}.`))}>×</button>
          {/if}
        </span>
      {:else}
        <span class="t-meta c-faint">{night ? (own ? "None" : "Give this tier its own models first") : "None"}</span>
      {/each}
      {#if !off}
        {@const mine = grey ? [] : list}
        <Dropdown title="Add model" look="chip" help={night ? "Add a model for the night window" : "Add a model"}
          items={() => {
            const free = models.filter((m) => !mine.includes(m));
            if (!free.length) return [note(models.length ? "Every model is already in the list." : "Add a provider with models first.")];
            return free.map((m) => action(m, () => (night ? setNight(t, [...mine, m], `${t.title} uses ${m} at night.`) : setDay(t, [...mine, m], `${t.title} now uses ${m}.`))));
          }} />
      {/if}
      {#if !night && !usesStandard(t) && t.tier !== "standard"}
        <button class="btn-link" disabled={busy !== undefined} onclick={() => setDay(t, [], "")}>Use Standard's models</button>
      {/if}
    </div>
  </div>
{/snippet}

{#snippet tierRow(t: DelegateTier)}
  <div class="col" style="gap:8px">
    <div class="row" style="align-items:baseline;gap:8px">
      <span class="t-strong">{t.title}</span>
      <span class="t-meta c-faint">{t.useFor}</span>
      <span class="spacer"></span>
      {#if t.currentModel}<span class="t-meta c-muted">Now: {t.currentModel}</span>{/if}
    </div>
    {@render modelList(t, false)}
    {@render modelList(t, true)}
    <div class="col" style="gap:3px">
      <span class="t-meta c-faint">Or a Claude subagent</span>
      <div class="row">
        <Dropdown title={t.claude ? cap(t.claude) : "None"} look="chip"
          items={() => [
            action("None", () => setClaude(t, undefined), t.claude === undefined),
            ...claudeChoices.map((c) => action(cap(c), () => setClaude(t, c), c === t.claude)),
          ]} />
      </div>
    </div>
  </div>
{/snippet}

{#snippet tile(label: string, value: string, small = false)}
  <div class="panel col tile">
    <span class="t-meta c-muted">{label}</span>
    <span class={small ? "t-strong truncate" : "t-strong fig"} style={small ? "" : "font-size:22px"}>{value}</span>
  </div>
{/snippet}

<Page title="Delegates" subtitle="Hand bounded work to models on other providers, so it runs off your Claude limits.">
  <div class="tiles">
    <div class="panel col tile">
      <span class="t-meta c-muted">Gateway</span>
      <div class="row" style="gap:6px;align-items:center"><StatusDot tone={gatewayTone} /><span class="t-strong">{busy ?? gatewayWord}</span></div>
      <div class="row" style="gap:6px;flex-wrap:wrap">
        {#if !d?.gatewayInstalled}
          <button class="btn-quiet" disabled={busy !== undefined}
            onclick={() => { checkResult = undefined; void run(["gateway", "install"], "Gateway installed.", "Installing the gateway. This can take a few minutes."); }}>Install</button>
        {:else}
          <button class="btn-quiet" disabled={busy !== undefined || d.gatewayRunning}
            onclick={() => run(["gateway", "start"], "Gateway started.", "Starting the gateway.")}>Start</button>
          <button class="btn-quiet" disabled={busy !== undefined || !d.gatewayRunning}
            onclick={() => { checkResult = undefined; void run(["gateway", "stop"], "Gateway stopped.", "Stopping the gateway."); }}>Stop</button>
          <button class="btn-quiet" disabled={busy !== undefined || checking || !d.gatewayRunning} onclick={() => checkModels()}>{checking ? "Checking..." : "Check models"}</button>
        {/if}
      </div>
      {#if checkResult}<span class="t-meta truncate" class:c-muted={checkResult !== "Check failed"} title={checkResult} style:color={checkResult === "Check failed" ? "var(--negative)" : undefined}>{checkResult}</span>{/if}
    </div>
    {@render tile("Requests today", String(d?.usageToday.requests ?? 0))}
    {@render tile("Tokens, 7 days", fmt.tokens(tokens7))}
    {@render tile("Model in use now", standard?.currentModel ?? d?.currentModel ?? "None yet", true)}
  </div>

  <div class="panel col" style="padding:16px;gap:12px">
    <span class="t-section">Which model does what</span>
    {#if models.length === 0}
      <Notice icon="info" tone="neutral" text="Add a provider with models first." />
    {/if}
    {#each d?.tiers ?? [] as t, i (t.tier)}
      {#if i > 0}<div style="height:1px;background:var(--rule)"></div>{/if}
      {@render tierRow(t)}
    {/each}
    <span class="t-meta c-faint">Night window: {d?.nightStart ?? "17:00"}–{d?.nightEnd ?? "03:00"}. Night models apply inside it.</span>
  </div>

  <div class="panel col" style="padding:16px;gap:12px">
    <div class="row" style="gap:12px;align-items:center">
      <div class="col" style="gap:2px;flex:1;min-width:0">
        <span class="t-section">Let Claude delegate</span>
        <span class="t-meta c-faint">Adds a short, marked section to your global CLAUDE.md for every account. Turning it off removes it; a backup is kept.</span>
      </div>
      <Switch checked={d?.instructions ?? false} label="Let Claude delegate"
        onchange={(on) => run(["instructions", on ? "on" : "off"], on ? "Claude can now delegate." : "Claude no longer gets the delegate instructions.")} />
    </div>
    {#if d?.instructionsConflict}
      <Notice icon="warning" tone="warning" text="Your CLAUDE.md also has its own delegation section; keep one of them." />
    {/if}
    <div class="row" style="gap:10px;align-items:center;flex-wrap:wrap">
      <span class="t-body">How often</span>
      <Segmented options={[{ value: "rarely", title: "Rarely" }, { value: "balanced", title: "Balanced" }, { value: "often", title: "Often" }]}
        value={frequency} onchange={(f) => run(["frequency", f], `Claude will delegate ${f}.`)} />
      <span class="t-meta c-faint">{frequencyHelp[frequency]}</span>
    </div>
    <div>
      <button class="link" onclick={() => (showPreview = !showPreview)} aria-expanded={showPreview}>
        {showPreview ? "▾" : "▸"} Show what it adds
      </button>
    </div>
    {#if showPreview}
      <pre class="preview selectable">{d?.instructionsPreview ?? ""}</pre>
    {/if}
  </div>

  <SectionHeader title="Providers" large>
    {#snippet trailing()}<button class="btn-quiet" onclick={() => (adding = !adding)}>{adding ? "Close" : "Add provider"}</button>{/snippet}
  </SectionHeader>

  {#if adding}
    <div class="panel col" style="padding:16px;gap:10px">
      <span class="t-strong">Add a provider</span>
      <div class="row" style="gap:8px">
        <input class="field" style="width:180px" placeholder="name, e.g. model-studio" bind:value={name} />
        <Dropdown title={kindTitle(kind)} look="chip"
          items={() => [action("OpenAI-compatible", () => (kind = "openai"), kind === "openai"), action("Anthropic-compatible", () => (kind = "anthropic"), kind === "anthropic")]} />
        <input class="field" style="flex:1" placeholder="https://example.com/v1" bind:value={address} />
      </div>
      <div class="row" style="gap:8px">
        <input class="field" style="flex:1" placeholder="models, comma separated" bind:value={modelsText}
          onkeydown={(e) => { if (e.key === "Enter") void add(); }} />
        <button class="btn-primary" disabled={!name.trim() || !address.trim()} onclick={add}>Add</button>
      </div>
      <div class="row" style="gap:8px;align-items:center">
        <button class="btn-quiet" onclick={preset}>Use the Alibaba Cloud Model Studio preset</button>
        <span class="t-meta c-faint">Set the key after adding. It is kept in an owner-only file and never shown again.</span>
      </div>
    </div>
  {/if}

  {#if providers.length === 0 && !adding}
    <Notice icon="info" tone="neutral" text="No providers yet. Use Add provider to connect one." />
  {/if}

  {#each providers as p (p.name)}
    <div class="panel col" style="padding:14px 16px;gap:10px">
      <div class="row" style="gap:12px;align-items:center">
        <div class="col" style="gap:2px;flex:1;min-width:0">
          <span class="t-strong">{p.name}</span>
          <span class="t-meta c-faint truncate selectable">{kindTitle(p.kind)} · {p.baseURL}</span>
          <span class="t-meta c-muted selectable">{p.models.length ? p.models.join(", ") : "No models"}</span>
        </div>
        <Pill text={p.hasKey ? "Key set" : "No key"} tone={p.hasKey ? "positive" : "warning"} />
        <button class="btn-quiet" onclick={() => { keying = keying === p.name ? undefined : p.name; key = ""; editing = undefined; }}>Set key</button>
        <button class="btn-quiet" onclick={() => { editing = editing === p.name ? undefined : p.name; editText = p.models.join(", "); keying = undefined; key = ""; }}>Models</button>
        <button class="btn-quiet tone-negative" onclick={() => run(["provider", "remove", p.name], `Removed ${p.name}.`)}>Remove</button>
      </div>
      {#if keying === p.name}
        <div class="row" style="gap:8px">
          <input class="field" style="flex:1" type="password" autocomplete="off" placeholder="key for {p.name}" bind:value={key}
            onkeydown={(e) => { if (e.key === "Enter") void saveKey(p); }} />
          <button class="btn-primary" disabled={!key.trim()} onclick={() => saveKey(p)}>Save</button>
          <button class="btn-quiet" onclick={() => { keying = undefined; key = ""; }}>Cancel</button>
        </div>
      {/if}
      {#if editing === p.name}
        <div class="row" style="gap:8px">
          <input class="field" style="flex:1" placeholder="model-a, model-b" bind:value={editText}
            onkeydown={(e) => { if (e.key === "Enter") void saveModels(p); }} />
          <button class="btn-primary" onclick={() => saveModels(p)}>Save</button>
          <button class="btn-quiet" onclick={() => (editing = undefined)}>Cancel</button>
        </div>
      {/if}
    </div>
  {/each}

  <div class="panel col" style="padding:16px;gap:12px">
    <span class="t-section">Usage, last 7 days</span>
    {#if (d?.usage7Days.requests ?? 0) === 0 && (d?.usageByModel.length ?? 0) === 0}
      <span class="t-body c-muted">No delegated requests in the last 7 days.</span>
    {:else}
      <div class="bars">
        {#each days as x (x.day)}
          <div class="bar">
            <span class="t-meta c-muted tnum">{x.requests}</span>
            <div class="fill" style="height:{Math.max(x.requests === 0 ? 2 : 4, (70 * x.requests) / peak)}px;opacity:{x.requests === 0 ? 0.25 : 1}"></div>
            <span class="t-meta c-faint">{x.day.slice(-5)}</span>
          </div>
        {/each}
      </div>
      <div style="height:1px;background:var(--rule)"></div>
      <table class="usage">
        <thead><tr><th>Model</th><th>Requests</th><th>Failures</th><th>Tokens in</th><th>Tokens out</th></tr></thead>
        <tbody>
          {#each d?.usageByModel ?? [] as r (r.model)}
            <tr>
              <td class="truncate">{r.model}</td>
              <td>{r.requests}</td>
              <td style:color={r.failures > 0 ? "var(--warning)" : undefined}>{r.failures}</td>
              <td>{fmt.tokens(r.inputTokens)}</td>
              <td>{fmt.tokens(r.outputTokens)}</td>
            </tr>
          {/each}
        </tbody>
      </table>
    {/if}
  </div>
</Page>

<style>
  .tiles { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 12px; align-items: stretch; }
  .tile { padding: 14px; gap: 6px; height: 148px; box-sizing: border-box; overflow: hidden; min-width: 0; }
  .mchip {
    display: inline-flex; align-items: center; gap: 5px; height: 24px; padding: 0 4px 0 8px; max-width: 100%;
    font-size: var(--t-body); color: var(--text); background: var(--sheet);
    border: 1px solid var(--border); border-radius: 7px;
  }
  .mname { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .hdot { width: 6px; height: 6px; border-radius: 50%; flex: none; background: var(--faint); }
  .hdot.ok { background: var(--positive); }
  .hdot.bad { background: var(--negative); }
  .mbtn { background: none; border: 0; padding: 0 3px; color: var(--muted); font-size: 13px; line-height: 1; cursor: default; }
  .mbtn:disabled { opacity: 0.3; }
  .link { background: none; border: 0; padding: 0; color: var(--data); font-size: var(--t-meta); font-weight: 500; cursor: default; }
  .preview {
    margin: 0; padding: 10px; height: 180px; overflow: auto; white-space: pre-wrap;
    font: 11px ui-monospace, SFMono-Regular, Menlo, monospace; color: var(--muted);
    background: var(--raised); border-radius: 8px;
  }
  .bars { display: flex; align-items: flex-end; gap: 8px; height: 110px; }
  .bar { flex: 1; display: flex; flex-direction: column; align-items: center; justify-content: flex-end; gap: 4px; }
  .fill { width: 100%; background: var(--data); border-radius: 3px; }
  .usage { width: 100%; border-collapse: collapse; font-size: var(--t-body); font-variant-numeric: tabular-nums; }
  .usage th { text-align: right; font-size: var(--t-meta); font-weight: 600; color: var(--muted); padding: 0 0 6px 18px; }
  .usage td { text-align: right; padding: 3px 0 3px 18px; }
  .usage th:first-child, .usage td:first-child { text-align: left; padding-left: 0; max-width: 260px; }
</style>
