<script lang="ts">
  // Delegates: bounded work handed to models on other providers, through a local gateway, so it
  // runs off the Claude limits. Keys go to an owner-only file and are never shown again.
  import { app } from "../lib/app.svelte";
  import { fmt } from "../lib/fmt";
  import type { DelegateProvider, DelegateTotals } from "../lib/types";
  import Page from "../components/Page.svelte";
  import Pill from "../components/Pill.svelte";
  import Notice from "../components/Notice.svelte";
  import Switch from "../components/Switch.svelte";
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

  const gatewayText = $derived(
    !d?.gatewayInstalled ? "Not installed" : d.gatewayRunning ? `Running on port ${d.port}` : "Stopped");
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
    await run(args, `Added ${n}. Set its key next.`);
  }

  function preset() {
    kind = "openai";
    address = "https://dashscope-intl.aliyuncs.com/compatible-mode/v1";
    if (!name.trim()) name = "model-studio";
  }

  async function setDefault(m: string) {
    await run(["default", m, ...(d?.nightModel ? ["--night", d.nightModel] : [])], `Default model is now ${m}.`);
  }

  async function setNight(m: string | undefined) {
    if (!d?.defaultModel) return;
    await run(["default", d.defaultModel, "--night", m ?? "none"], m ? `Night model is now ${m}.` : "Same model all day.");
  }
</script>

{#snippet totals(label: string, t: DelegateTotals | undefined)}
  <div class="row" style="gap:18px;align-items:center">
    <span class="t-strong" style="width:100px">{label}</span>
    <div class="col" style="gap:1px"><span class="t-strong fig">{t?.requests ?? 0}</span><span class="t-meta c-faint">Requests</span></div>
    <div class="col" style="gap:1px"><span class="t-strong fig">{t?.failures ?? 0}</span><span class="t-meta c-faint">Failures</span></div>
    <div class="col" style="gap:1px"><span class="t-strong fig">{fmt.tokens(t?.inputTokens ?? 0)}</span><span class="t-meta c-faint">Input tokens</span></div>
    <div class="col" style="gap:1px"><span class="t-strong fig">{fmt.tokens(t?.outputTokens ?? 0)}</span><span class="t-meta c-faint">Output tokens</span></div>
  </div>
{/snippet}

<Page title="Delegates" subtitle="Hand bounded work (bulk reading, first-pass reviews, drafts, mechanical edits) to models on other providers, so it runs off your Claude limits. Claude starts them with spillover delegate.">
  <div class="panel row" style="padding:16px;gap:12px;align-items:center">
    <div class="col" style="gap:2px;flex:1;min-width:0">
      <span class="t-strong">Let Claude delegate</span>
      <span class="t-meta c-faint">Adds a short, marked section to your global CLAUDE.md for every account; turning it off removes it. A backup is kept.</span>
    </div>
    <Switch checked={d?.instructions ?? false} label="Let Claude delegate"
      onchange={(on) => run(["instructions", on ? "on" : "off"], on ? "Claude can now delegate." : "Claude no longer gets the delegate instructions.")} />
  </div>

  <div class="panel row" style="padding:16px;gap:10px;align-items:center">
    <div class="col" style="gap:2px;flex:1;min-width:0">
      <span class="t-section">Gateway</span>
      <span class="t-meta c-faint">{busy ?? gatewayText}</span>
    </div>
    {#if checkResult}
      <Pill text={checkResult} tone={checkResult.startsWith("ok") ? "positive" : "negative"} />
    {/if}
    {#if !d?.gatewayInstalled}
      <button class="btn-primary" disabled={busy !== undefined}
        onclick={() => { checkResult = undefined; void run(["gateway", "install"], "Gateway installed.", "Installing the gateway. This can take a few minutes."); }}>Install</button>
    {:else}
      <button class="btn-quiet" disabled={busy !== undefined || d.gatewayRunning}
        onclick={() => run(["gateway", "start"], "Gateway started.", "Starting the gateway.")}>Start</button>
      <button class="btn-quiet" disabled={busy !== undefined || !d.gatewayRunning}
        onclick={() => { checkResult = undefined; void run(["gateway", "stop"], "Gateway stopped.", "Stopping the gateway."); }}>Stop</button>
      <button class="btn-quiet" disabled={busy !== undefined || !d.gatewayRunning} onclick={check}>Check</button>
    {/if}
  </div>

  <div class="panel col" style="padding:16px;gap:12px">
    <span class="t-section">Models</span>
    <div class="row" style="align-items:center;gap:10px">
      <span class="t-body c-muted">In use now</span><span class="spacer" style="flex:1"></span>
      <span class="t-strong">{d?.currentModel ?? "None yet"}</span>
    </div>
    <div class="row" style="align-items:center;gap:10px">
      <span class="t-body" style="flex:1">Default model</span>
      <Dropdown title={d?.defaultModel ?? "Choose a model"} help="The model delegates use by day"
        items={() => models.length ? models.map((m) => action(m, () => setDefault(m), m === d?.defaultModel)) : [note("Add a provider with models first.")]} />
    </div>
    <div class="row" style="align-items:center;gap:10px">
      <span class="t-body" style="flex:1">Night model</span>
      <Dropdown title={d?.nightModel ?? "Same all day"} help="The model delegates use in the night window"
        items={() => !d?.defaultModel ? [note("Choose a default model first.")] : [
          action("Same all day", () => setNight(undefined), !d.nightModel),
          ...models.map((m) => action(m, () => setNight(m), m === d.nightModel)),
        ]} />
    </div>
    <div class="row" style="align-items:center;gap:10px">
      <span class="t-body" style="flex:1">Night window</span>
      <span class="t-body c-muted">{d?.nightStart ?? "17:00"}–{d?.nightEnd ?? "03:00"}</span>
    </div>
  </div>

  {#if providers.length === 0}
    <Notice icon="info" tone="neutral" text="No providers yet. Add one below, or take in an existing LiteLLM gateway folder with spillover delegate import <folder>." />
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

  <div class="panel col" style="padding:16px;gap:10px">
    <span class="t-section">Add a provider</span>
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

  <div class="panel col" style="padding:16px;gap:12px">
    <span class="t-section">Usage</span>
    {@render totals("Today", d?.usageToday)}
    <div style="height:1px;background:var(--rule)"></div>
    {@render totals("Last 7 days", d?.usage7Days)}
  </div>
</Page>
