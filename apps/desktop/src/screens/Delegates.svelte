<script lang="ts">
  // Delegates: bounded work handed to models on other providers, through a local gateway, so it
  // runs off the Claude limits. Keys go to an owner-only file and are never shown again.
  import { app } from "../lib/app.svelte";
  import { fmt } from "../lib/fmt";
  import type { DelegateClaude, DelegateFrequency, DelegateProvider, DelegateTier } from "../lib/types";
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

  async function check() {
    checkResult = undefined;
    const out = await run(["gateway", "check"], undefined, "Checking the gateway.");
    checkResult = out === undefined ? "failed" : `ok: ${out.trim().replace(/^OK\s+/, "")}`;
  }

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
  const ownModel = (t: DelegateTier) => (t.tier === "standard" ? (t.model ?? d?.defaultModel) : t.model);
  const days = $derived(d?.usageByDay ?? []);
  const peak = $derived(Math.max(1, ...days.map((x) => x.requests)));

  let adding = $state(false);
  let showPreview = $state(false);

  const tier = (t: DelegateTier, rest: string[], done: string) => run(["tier", t.tier, ...rest], done);
  const setModel = (t: DelegateTier, m: string | undefined) =>
    m === undefined
      ? tier(t, ["standard"], `${t.title} now follows Standard.`)
      : tier(t, [m], `${t.title} now uses ${m}.`);
  const setNight = (t: DelegateTier, m: string | undefined) =>
    tier(t, ["--night", m ?? "none"], m ? `${t.title} uses ${m} at night.` : `No night model for ${t.title}.`);
  const setClaude = (t: DelegateTier, c: DelegateClaude | undefined) =>
    tier(t, ["--claude", c ?? "none"], c ? `${t.title} can use a ${cap(c)} subagent.` : `No Claude subagent for ${t.title}.`);
</script>

{#snippet tierRow(t: DelegateTier)}
  {@const own = ownModel(t)}
  <div class="col" style="gap:8px">
    <div class="row" style="align-items:baseline;gap:8px">
      <span class="t-strong">{t.title}</span>
      <span class="t-meta c-faint">{t.useFor}</span>
      <span class="spacer"></span>
      {#if t.currentModel}<span class="t-meta c-muted">now: {t.currentModel}</span>{/if}
    </div>
    <div class="row" style="gap:16px;align-items:flex-end;flex-wrap:wrap">
      <div class="col" style="gap:3px">
        <span class="t-meta c-faint">Model</span>
        <Dropdown title={own ?? (t.tier === "standard" ? "Choose a model" : "Same as Standard")} look="chip"
          items={() => [
            ...(t.tier === "standard" ? [] : [action("Same as Standard", () => setModel(t, undefined), t.model === undefined)]),
            ...(models.length ? models.map((m) => action(m, () => setModel(t, m), m === own)) : [note("Add a provider with models first.")]),
          ]} />
      </div>
      <div class="col" style="gap:3px" style:opacity={own ? 1 : 0.5}>
        <span class="t-meta c-faint">At night</span>
        <Dropdown title={t.nightModel ?? "None"} look="chip" help={own ? "The model used in the night window" : "Give this tier its own model first"}
          items={() => !own ? [note("Give this tier its own model first.")] : [
            action("None", () => setNight(t, undefined), t.nightModel === undefined),
            ...models.map((m) => action(m, () => setNight(t, m), m === t.nightModel)),
          ]} />
      </div>
      <div class="col" style="gap:3px">
        <span class="t-meta c-faint">Or a Claude subagent</span>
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
  <div class="panel col" style="padding:14px;gap:6px;flex:1;min-width:0">
    <span class="t-meta c-muted">{label}</span>
    <span class={small ? "t-strong truncate" : "t-strong fig"} style={small ? "" : "font-size:22px"}>{value}</span>
  </div>
{/snippet}

<Page title="Delegates" subtitle="Hand bounded work to models on other providers, so it runs off your Claude limits.">
  <div class="row" style="gap:12px;align-items:stretch">
    <div class="panel col" style="padding:14px;gap:6px;flex:1;min-width:0">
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
          <button class="btn-quiet" disabled={busy !== undefined || !d.gatewayRunning} onclick={check}>Check</button>
        {/if}
      </div>
      {#if checkResult}<div><Pill text={checkResult} tone={checkResult.startsWith("ok") ? "positive" : "negative"} /></div>{/if}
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
