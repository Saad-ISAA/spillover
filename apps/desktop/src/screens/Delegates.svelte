<script lang="ts">
  // Delegates: bounded work handed to models on other providers, through a local gateway, so it
  // runs off the Claude limits. Keys go to an owner-only file and are never shown again.
  import { onMount } from "svelte";
  import { app } from "../lib/app.svelte";
  import { fmt } from "../lib/fmt";
  import { span } from "../lib/gateway";
  import type {
    ComfyModel, DelegateClaude, DelegateFrequency, DelegateGatewayStatus, DelegateModelHealth, DelegateProvider, DelegateTier, Tone,
  } from "../lib/types";
  import Page from "../components/Page.svelte";
  import Pill from "../components/Pill.svelte";
  import Notice from "../components/Notice.svelte";
  import Switch from "../components/Switch.svelte";
  import Segmented from "../components/Segmented.svelte";
  import StatusDot from "../components/StatusDot.svelte";
  import StatTile from "../components/StatTile.svelte";
  import Tabs from "../components/Tabs.svelte";
  import Dropdown, { action, note } from "../components/Dropdown.svelte";
  import DelegatesMedia from "./DelegatesMedia.svelte";
  import { CAP_CHOICES, accountLine, accountsSummary } from "../lib/claudeAccounts";

  type Tab = "routing" | "media" | "providers" | "instructions" | "gateway";
  const tab = $derived(app.tab("delegates", "routing") as Tab);

  const d = $derived(app.state?.delegate);
  const providers = $derived(d?.providers ?? []);
  const models = $derived(d?.models ?? []);

  let busy = $state<string | undefined>(undefined);
  let checkResult = $state<string | undefined>(undefined);
  let name = $state("");
  let kind = $state<"openai" | "anthropic" | "comfyui">("openai");
  let address = $state("");
  let modelsText = $state("");
  let keying = $state<string | undefined>(undefined);
  let key = $state("");
  let editing = $state<string | undefined>(undefined);
  let editText = $state("");
  let adding = $state(false);

  const kindTitle = (k: string) => (k === "openai" ? "OpenAI-compatible" : k === "comfyui" ? "ComfyUI server" : "Anthropic-compatible");
  const parse = (t: string) => t.split(",").map((m) => m.trim()).filter(Boolean);

  async function run(args: string[], done?: string, working?: string, stdin?: string) {
    busy = working ?? "";
    try {
      return await app.delegate(args, done, stdin);
    } finally {
      busy = undefined;
    }
  }

  // Checks every model the gateway serves (several at once) and shows the count in the tile.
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
        const all = Object.values(JSON.parse(out) as Record<string, { ok: boolean; notServed?: string }>);
        const r = all.filter((x) => !x.notServed);
        const skipped = all.length - r.length;
        checkResult = `${r.filter((x) => x.ok).length} of ${r.length} models answering`
          + (skipped ? `, ${skipped} not in the gateway (no key)` : "");
      } catch {
        checkResult = "Checked";
      }
    } finally {
      checking = false;
    }
  }

  /** One model, from the Gateway tab's table. */
  let checkingOne = $state<string | undefined>(undefined);
  async function checkOne(m: string) {
    checkingOne = m;
    try {
      const out = await app.delegate(["gateway", "check", m]);
      if (out !== undefined) app.show("success", `${m} is answering.`);
    } finally {
      checkingOne = undefined;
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
    if (h.notServed) return `${h.notServed[0].toUpperCase()}${h.notServed.slice(1)}, checked ${clock(h.checkedAt)}`;
    return `Not answering${h.answeredBy ? ` (the gateway used ${h.answeredBy} instead)` : ""}, checked ${clock(h.checkedAt)}`;
  }
  const healthTone = (m: string) => { const h = health(m); return !h || h.notServed ? "grey" : h.ok ? "ok" : "bad"; };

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
    if (kind !== "comfyui" && modelsText.trim()) args.push("--models", parse(modelsText).join(","));
    const server = kind === "comfyui";
    name = "";
    address = "";
    modelsText = "";
    adding = false;
    await run(args, server ? `Added ${n}. Import a workflow next.` : `Added ${n}. Set its key next.`);
  }

  // MARK: ComfyUI servers

  let importing = $state<{ server: string; file: string } | undefined>(undefined);
  let templateName = $state("");
  let templateKind = $state<"image" | "video">("image");
  const templates = (server: string) => (d?.media?.templates ?? []).filter((t) => t.provider === server);
  const serverModels = (server: string) => (d?.media?.comfyModels ?? []).filter((m) => m.provider === server);
  const templateNote = (t: { kind: string; placeholders: string[] }) =>
    t.placeholders.includes("image") ? (t.kind === "image" ? "image edit" : "video from image") : t.kind;
  function modelStatus(m: ComfyModel): [string, Tone] {
    if (!m.allowed) return ["On the server, not used", "neutral"];
    switch (m.status) {
      case "usable": return [`Usable · ${m.kind ?? ""}`, "positive"];
      case "importable": return [`Workflow available · ${m.kind ?? ""}`, "neutral"];
      case "unused": return [`Not used by delegates · ${m.family || "other"}`, "neutral"];
      default: return ["No workflow yet", "warning"];
    }
  }

  async function setAllowed(server: string, m: ComfyModel, on: boolean) {
    await run(["media", on ? "allow" : "disallow", server, m.file], on ? `Delegates may now run ${m.file}.` : `Delegates no longer run ${m.file}.`);
  }

  async function importOfficial(server: string, m: ComfyModel) {
    const official = m.official[0];
    if (!official) return;
    const out = await run(["media", "import-workflow", "--from-server", server, "--template", official, "--model", m.file, "--json"], undefined, `Importing ${official}.`);
    if (out === undefined) return;
    try {
      const r = JSON.parse(out) as { template: { name: string }; notes: string[] };
      app.show("success", `Saved ${server}/${r.template.name}. Add it under Images & video.${r.notes.length ? " " + r.notes.join(" ") : ""}`);
    } catch {
      app.show("success", `Imported ${official}.`);
    }
  }

  async function chooseWorkflow(server: string) {
    const file = await app.chooseFile("Choose a workflow exported from ComfyUI with Export (API)", ["json"]);
    if (!file) return;
    importing = { server, file };
    templateName = (file.split("/").pop() ?? "").replace(/\.json$/i, "").toLowerCase().replace(/[^a-z0-9_-]/g, "-");
    templateKind = templateName.includes("video") ? "video" : "image";
  }

  async function saveWorkflow() {
    if (!importing) return;
    const { server, file } = importing;
    importing = undefined;
    const out = await run(["media", "import-workflow", file, "--name", templateName.trim(), "--kind", templateKind, "--server", server]);
    if (out !== undefined) app.show("success", `Saved ${server}/${templateName.trim()}. Add it under Images & video.`);
  }

  async function checkServer(server: string) {
    await run(["media", "models", "--server", server, "--json"], undefined, `Reading ${server}'s models.`);
    const out = await run(["media", "check", "--json"], undefined, `Checking ${server}.`);
    if (out === undefined) return;
    try {
      const mine = (JSON.parse(out) as { model: string; ok: boolean }[]).filter((r) => r.model.startsWith(server + "/"));
      const ok = mine.filter((r) => r.ok).length;
      app.show(ok === mine.length ? "success" : "error", mine.length ? `${ok} of ${mine.length} templates of ${server} ready.` : `Checked ${server}.`);
    } catch {
      app.show("success", `Checked ${server}.`);
    }
  }

  function preset() {
    kind = "openai";
    address = "https://dashscope-intl.aliyuncs.com/compatible-mode/v1";
    if (!name.trim()) name = "model-studio";
  }

  async function importFolder() {
    const folder = await app.chooseFolder("Choose a LiteLLM gateway folder (with litellm.yaml and .env)");
    if (!folder) return;
    const out = await run(["import", folder], undefined, "Importing providers.");
    if (out !== undefined) app.show("success", out.trim().split("\n")[0] || "Imported.");
  }

  const standard = $derived(d?.tiers.find((t) => t.tier === "standard"));
  const gatewayTone = $derived<Tone>(!d?.gatewayInstalled ? "warning" : d.gatewayRunning ? "positive" : "negative");
  const gatewayWord = $derived(!d?.gatewayInstalled ? "Not installed" : d.gatewayRunning ? "Running" : "Stopped");
  const frequency = $derived<DelegateFrequency>(d?.frequency ?? "balanced");
  const frequencyHelp: Record<DelegateFrequency, string> = {
    rarely: "Only for large, clearly bounded jobs.",
    balanced: "For bulk reading, first-pass reviews and drafts.",
    often: "Whenever a chunk of work can be handed off.",
  };
  const claudeChoices: DelegateClaude[] = ["haiku", "sonnet", "opus"];
  const cap = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);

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

  // MARK: Status strip

  /** Every model a tier can use (its own lists, by day and at night), each once. */
  const routed = $derived.by(() => {
    const set = new Set<string>();
    for (const t of d?.tiers ?? []) for (const m of [...dayList(t), ...t.nightModels]) set.add(m);
    return [...set];
  });
  const failing = $derived(routed.filter((m) => health(m)?.ok === false));
  const checked = $derived(routed.filter((m) => health(m)));
  const lastCheckLine = $derived.by(() => {
    if (checking) return "Checking models…";
    if (checkResult) return checkResult;
    const at = lastChecked();
    return at ? `Last check ${fmt.relative(new Date(at * 1000), app.now)}` : "Not checked yet";
  });

  // MARK: Night window

  let nightStart = $state("");
  let nightEnd = $state("");
  // Only a change of the saved window resets the fields (the state reloads every 30 seconds).
  const savedStart = $derived(d?.nightStart ?? "17:00");
  const savedEnd = $derived(d?.nightEnd ?? "03:00");
  $effect(() => { nightStart = savedStart; nightEnd = savedEnd; });
  const nightChanged = $derived(!!d && (nightStart !== d.nightStart || nightEnd !== d.nightEnd));
  const saveWindow = () =>
    d?.defaultModel && run(["default", d.defaultModel, "--window", `${nightStart}-${nightEnd}`], `Night now runs ${nightStart}–${nightEnd}.`);

  // MARK: Instructions

  let copied = $state(false);
  async function copyPreview() {
    try {
      await navigator.clipboard.writeText(d?.instructionsPreview ?? "");
      copied = true;
      setTimeout(() => (copied = false), 1500);
    } catch {
      app.show("error", "Could not copy to the clipboard.");
    }
  }

  // MARK: Gateway tab

  let gw = $state<DelegateGatewayStatus | undefined>(undefined);
  let log = $state<string | undefined>(undefined);
  let loadingLog = $state(false);
  async function refreshGateway() {
    gw = await app.gatewayStatus();
    loadingLog = true;
    try { log = await app.gatewayLog(40); } finally { loadingLog = false; }
  }
  const running = $derived(!!d?.gatewayRunning);
  $effect(() => {
    if (tab === "gateway") {
      void running;
      void refreshGateway();
    }
  });
  const providerOf = (m: string) => providers.find((p) => p.models.includes(m))?.name ?? "—";

  // MARK: Claude accounts

  const accounts = $derived(d?.claudeAccounts ?? []);
  const setAccount = (id: string, name: string, on: boolean) =>
    run(["accounts", on ? "on" : "off", id], on ? `Delegated runs may use ${name}.` : `Delegated runs no longer use ${name}.`);
  const setCap = (id: string, name: string, pct: number) =>
    run(["accounts", "cap", id, String(pct)], `${name} is used up to ${pct}% of its limit.`);
</script>

{#snippet accountsPanel()}
  <div class="panel col" style="gap:10px">
    <div class="col" style="gap:2px">
      <span class="t-section">Claude accounts</span>
      <span class="t-meta c-faint">Switched-on accounts take delegated runs first, on the tier's Claude model, the one with the most limit left. Past its cap, or with its limit not known, an account is skipped and runs go to the providers.</span>
    </div>
    {#if accounts.length === 0}
      <span class="t-body c-muted">No account is signed in to Claude yet.</span>
    {:else}
      {#each accounts as a (a.id)}
        <div class="row" style="gap:10px;align-items:center;min-width:0">
          <div class="col" style="gap:2px;flex:1;min-width:0">
            <span class="t-strong truncate">{a.name}</span>
            <span class="t-meta truncate" class:c-faint={!a.on || a.available} class:c-muted={a.on && !a.available}>{accountLine(a)}</span>
          </div>
          <Dropdown title="Cap {Math.round(a.cap)}%" look="chip" help="Stop using this account past this much of its limit"
            items={() => CAP_CHOICES.map((pct) => action(`${pct}%`, () => setCap(a.id, a.name, pct), Math.round(a.cap) === pct))} />
          <Switch checked={a.on} label="Use {a.name} for delegated runs" onchange={(on) => setAccount(a.id, a.name, on)} />
        </div>
      {/each}
      <span class="t-meta c-muted">{accountsSummary(accounts, !!d?.paused)}</span>
    {/if}
  </div>
{/snippet}

{#snippet modelList(t: DelegateTier, night: boolean)}
  {@const own = t.tier === "standard" || t.models.length > 0}
  {@const list = night ? t.nightModels : usesStandard(t) ? (standard ? dayList(standard) : []) : dayList(t)}
  {@const grey = night ? !own : usesStandard(t)}
  {@const off = night && !own}
  <div class="col" style="gap:6px;min-width:0" style:opacity={grey ? 0.55 : 1}>
    <span class="t-meta-strong c-faint">{night ? "At night" : "By day"}</span>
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
    </div>
  </div>
{/snippet}

{#snippet tierCard(t: DelegateTier)}
  <div class="panel tier">
    <div class="row" style="align-items:baseline;gap:8px;min-width:0">
      <span class="t-section">{t.title}</span>
      <span class="t-meta c-faint truncate" style="flex:1">{t.useFor}</span>
      {#if t.currentModel}<span class="t-meta c-muted truncate" style="max-width:40%">Now: <span class="c-text">{t.currentModel}</span></span>{/if}
    </div>
    {#if t.tier !== "standard"}
      <label class="row" style="gap:8px;align-self:flex-start">
        <Switch checked={usesStandard(t)} label="Use Standard's models for {t.title}"
          onchange={(on) => (on ? setDay(t, [], "") : setDay(t, standard ? dayList(standard) : [], `${t.title} now has its own models.`))} />
        <span class="t-body">Use Standard's models</span>
      </label>
    {/if}
    <div class="two">
      {@render modelList(t, false)}
      {@render modelList(t, true)}
    </div>
    <div class="row sub-row">
      <span class="t-body c-muted">Or a Claude subagent</span>
      <span class="spacer"></span>
      <Dropdown title={t.claude ? cap(t.claude) : "None"} look="chip"
        items={() => [
          action("None", () => setClaude(t, undefined), t.claude === undefined),
          ...claudeChoices.map((c) => action(cap(c), () => setClaude(t, c), c === t.claude)),
        ]} />
    </div>
  </div>
{/snippet}

<Page title="Delegates" subtitle="Hand bounded work to models on other providers, so it runs off your Claude limits.">
  {#snippet actions()}
    <span class="status-pill" title="The local gateway that sends work to the providers"><StatusDot tone={gatewayTone} /><span>{gatewayWord}</span></span>
    {#if !d?.gatewayInstalled}
      <button class="btn-quiet" disabled={busy !== undefined}
        onclick={() => { checkResult = undefined; void run(["gateway", "install"], "Gateway installed.", "Installing the gateway. This can take a few minutes."); }}>Install</button>
    {:else if d.gatewayRunning}
      <button class="btn-quiet" disabled={busy !== undefined}
        onclick={() => { checkResult = undefined; void run(["gateway", "stop"], "Gateway stopped.", "Stopping the gateway."); }}>Stop</button>
    {:else}
      <button class="btn-quiet" disabled={busy !== undefined} onclick={() => run(["gateway", "start"], "Gateway started.", "Starting the gateway.")}>Start</button>
    {/if}
    <button class="btn-quiet" disabled={busy !== undefined || checking || !d?.gatewayRunning} onclick={() => checkModels()}>{checking ? "Checking…" : "Check models"}</button>
  {/snippet}

  <div class="tiles">
    <StatTile label="Gateway" value={busy || gatewayWord} small sub="Port {d?.port ?? 4000} · {lastCheckLine}"
      subTone={checkResult === "Check failed" ? "negative" : "neutral"} />
    <StatTile label="Working models" value={routed.length ? `${routed.length - failing.length} of ${routed.length}` : "None"}
      sub={checking ? "Checking every model…" : failing.length ? `Failing: ${fmt.list(failing)}` : checked.length < routed.length ? `${routed.length - checked.length} not checked yet` : routed.length ? "All answering" : "Add models to a tier"}
      subTone={failing.length ? "negative" : "neutral"} subIcon={failing.length ? "failure" : undefined} title={failing.join(", ")} />
    <StatTile label="Requests today" value={String(d?.usageToday.requests ?? 0)}
      sub={d?.usageToday.failures ? `${d.usageToday.failures} failed` : undefined} subTone={d?.usageToday.failures ? "negative" : "neutral"}
      link={{ text: "See usage", onclick: () => { app.tabs.usage = "delegated"; app.section = "usage"; } }} />
    <StatTile label="Model in use now" value={standard?.currentModel ?? d?.currentModel ?? "None yet"} small sub="Standard tier"
      title={standard?.currentModel ?? d?.currentModel ?? ""} />
  </div>

  <Tabs label="Delegates" value={tab} onchange={(v) => (app.tabs.delegates = v)}
    options={[{ value: "routing", title: "Routing" }, { value: "media", title: "Images & video" }, { value: "providers", title: "Providers" }, { value: "instructions", title: "Claude's instructions" }, { value: "gateway", title: "Gateway" }]} />

  {#if tab === "routing"}
    <span class="t-body c-muted">Each kind of work runs on the first working model in its list. Night models take over inside the night window.</span>
    {@render accountsPanel()}
    {#if models.length === 0}
      <Notice icon="info" tone="neutral" text="Add a provider with models first, under Providers." />
    {/if}
    {#each d?.tiers ?? [] as t (t.tier)}
      {@render tierCard(t)}
    {/each}
    <div class="panel row night">
      <div class="col" style="gap:2px;flex:1;min-width:0">
        <span class="t-strong">Night window</span>
        <span class="t-meta c-faint">Night models apply between these times, on this computer's clock.</span>
      </div>
      {#if d?.defaultModel}
        <input class="field time" type="time" aria-label="Night starts" bind:value={nightStart} />
        <span class="c-faint">–</span>
        <input class="field time" type="time" aria-label="Night ends" bind:value={nightEnd} />
        <button class="btn-quiet" disabled={!nightChanged || busy !== undefined || !nightStart || !nightEnd} onclick={saveWindow}>Save</button>
      {:else}
        <span class="t-body tnum">{d?.nightStart ?? "17:00"}–{d?.nightEnd ?? "03:00"}</span>
      {/if}
    </div>
  {:else if tab === "media"}
    <DelegatesMedia />
  {:else if tab === "providers"}
    <div class="row" style="gap:8px">
      <button class="btn-quiet" onclick={() => (adding = !adding)}>{adding ? "Close" : "Add provider"}</button>
      <button class="btn-quiet" disabled={busy !== undefined} onclick={importFolder} title="Take in the providers and keys of an existing LiteLLM gateway folder; the folder is left as it was">Import from a folder</button>
    </div>

    {#if adding}
      <div class="panel col" style="gap:10px">
        <span class="t-strong">Add a provider</span>
        <div class="row" style="gap:8px">
          <input class="field" style="width:180px" placeholder="name, e.g. model-studio" bind:value={name} />
          <Dropdown title={kindTitle(kind)} look="chip"
            items={() => [
              action("OpenAI-compatible", () => (kind = "openai"), kind === "openai"),
              action("Anthropic-compatible", () => (kind = "anthropic"), kind === "anthropic"),
              action("ComfyUI server", () => (kind = "comfyui"), kind === "comfyui"),
            ]} />
          <input class="field" style="flex:1" placeholder={kind === "comfyui" ? "http://host:8188" : "https://example.com/v1"} bind:value={address} />
        </div>
        <div class="row" style="gap:8px;align-items:center">
          {#if kind === "comfyui"}
            <span class="t-meta c-faint" style="flex:1">Images and video from your own workflows. Import them after adding.</span>
          {:else}
            <input class="field" style="flex:1" placeholder="models, comma separated" bind:value={modelsText}
              onkeydown={(e) => { if (e.key === "Enter") void add(); }} />
          {/if}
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
      {#if p.kind === "comfyui"}
      <div class="panel col" style="padding:14px 16px;gap:10px">
        <div class="row" style="gap:12px;align-items:center">
          <div class="col" style="gap:2px;flex:1;min-width:0">
            <span class="row" style="gap:8px;align-items:center"><span class="t-strong">{p.name}</span><Pill text="Images & video" tone="neutral" /></span>
            <span class="t-meta c-faint truncate selectable">ComfyUI server · {p.baseURL}</span>
          </div>
          <button class="btn-quiet" disabled={busy !== undefined} onclick={() => checkServer(p.name)}>Check</button>
          <button class="btn-quiet" onclick={() => chooseWorkflow(p.name)}>Import workflow…</button>
          <button class="btn-quiet tone-negative" onclick={() => run(["provider", "remove", p.name], `Removed ${p.name}.`)}>Remove</button>
        </div>
        <div class="row" style="gap:6px;flex-wrap:wrap">
          {#each templates(p.name) as t (t.name)}
            <span class="mchip plain" title="Placeholders: {t.placeholders.join(', ') || 'none'}"><span class="mname">{t.name}</span><span class="t-meta c-faint">{templateNote(t)}</span></span>
          {:else}
            <span class="t-meta c-faint">No workflow templates yet. Export a workflow from ComfyUI with Export (API), then import it.</span>
          {/each}
        </div>
        {#if serverModels(p.name).length}
          <div class="col" style="gap:6px;border-top:1px solid var(--border);padding-top:10px">
            <span class="t-meta c-muted">Models on this server. Delegates run only the ticked ones; the rest are never loaded.</span>
            {#each serverModels(p.name) as m (m.file)}
              {@const [label, tone] = modelStatus(m)}
              <div class="row" style="gap:8px;align-items:center;min-width:0">
                <input type="checkbox" checked={m.allowed} disabled={busy !== undefined} aria-label="Let delegates run {m.file}"
                  title={m.allowed ? "Delegates may run this model" : "Tick to let delegates run this model"}
                  onchange={(e) => setAllowed(p.name, m, (e.currentTarget as HTMLInputElement).checked)} />
                <span class="truncate selectable" class:c-muted={!m.allowed} style="min-width:0">{m.file}</span>
                <Pill text={label} {tone} />
                <span class="t-meta c-faint truncate" style="flex:1;min-width:0">{m.status === "usable" ? m.templates.join(", ") : (m.official[0] ?? "")}</span>
                {#if m.status === "importable" && m.official[0]}
                  <button class="btn-quiet" disabled={busy !== undefined} onclick={() => importOfficial(p.name, m)}
                    title="Turn {m.official[0]}, from {p.name}'s own library, into a template for {m.file}">Import</button>
                {/if}
              </div>
            {/each}
          </div>
        {/if}
        {#if importing?.server === p.name}
          <div class="row" style="gap:8px;align-items:center">
            <span class="t-meta c-muted truncate" style="max-width:200px" title={importing.file}>{importing.file.split("/").pop()}</span>
            <input class="field" style="width:180px" placeholder="template name" bind:value={templateName}
              onkeydown={(e) => { if (e.key === "Enter") void saveWorkflow(); }} />
            <Segmented options={[{ value: "image", title: "Image" }, { value: "video", title: "Video" }]} value={templateKind}
              onchange={(v) => (templateKind = v as "image" | "video")} />
            <button class="btn-primary" disabled={!templateName.trim()} onclick={saveWorkflow}>Save</button>
            <button class="btn-quiet" onclick={() => (importing = undefined)}>Cancel</button>
          </div>
          <span class="t-meta c-faint">Put {"{{prompt}}"} where the text goes; {"{{width}}"}, {"{{height}}"}, {"{{seed}}"}, {"{{frames}}"}, {"{{seconds}}"} and {"{{image}}"} are filled in too.</span>
        {/if}
      </div>
      {:else}
      <div class="panel col" style="padding:14px 16px;gap:10px">
        <div class="row" style="gap:12px;align-items:center">
          <div class="col" style="gap:2px;flex:1;min-width:0">
            <span class="t-strong">{p.name}</span>
            <span class="t-meta c-faint truncate selectable">{kindTitle(p.kind)} · {p.baseURL}</span>
          </div>
          <Pill text={p.hasKey ? "Key set" : "No key"} tone={p.hasKey ? "positive" : "warning"} />
          <button class="btn-quiet" onclick={() => { keying = keying === p.name ? undefined : p.name; key = ""; editing = undefined; }}>Set key</button>
          <button class="btn-quiet" onclick={() => { editing = editing === p.name ? undefined : p.name; editText = p.models.join(", "); keying = undefined; key = ""; }}>Models</button>
          <button class="btn-quiet tone-negative" onclick={() => run(["provider", "remove", p.name], `Removed ${p.name}.`)}>Remove</button>
        </div>
        <div class="row" style="gap:6px;flex-wrap:wrap">
          {#each p.models as m (m)}
            <span class="mchip plain" title={healthTip(m)}><span class="hdot {healthTone(m)}"></span><span class="mname">{m}</span></span>
          {:else}
            <span class="t-meta c-faint">No models</span>
          {/each}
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
      {/if}
    {/each}
  {:else if tab === "instructions"}
    <div class="panel col" style="gap:14px">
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
      <div class="rule"></div>
      <div class="col" style="gap:8px">
        <div class="row" style="gap:10px;align-items:center">
          <span class="t-body" style="flex:1">How often</span>
          <Segmented options={[{ value: "rarely", title: "Rarely" }, { value: "balanced", title: "Balanced" }, { value: "often", title: "Often" }]}
            value={frequency} onchange={(f) => run(["frequency", f], `Claude will delegate ${f}.`)} />
        </div>
        <div class="freq">
          {#each ["rarely", "balanced", "often"] as const as f (f)}
            <div class="col" style="gap:2px" class:dim={f !== frequency}>
              <span class="t-meta-strong">{cap(f)}</span>
              <span class="t-meta c-muted">{frequencyHelp[f]}</span>
            </div>
          {/each}
        </div>
      </div>
    </div>
    <div class="panel col" style="gap:10px">
      <div class="row">
        <span class="t-section">What it adds</span>
        <span class="spacer"></span>
        <button class="btn-quiet" onclick={copyPreview}>{copied ? "Copied" : "Copy"}</button>
      </div>
      <pre class="preview selectable">{d?.instructionsPreview ?? ""}</pre>
    </div>
  {:else}
    <div class="panel col" style="gap:12px">
      <div class="row" style="gap:8px">
        <span class="t-section">Gateway</span>
        <span class="spacer"></span>
        {#if !d?.gatewayInstalled}
          <button class="btn-quiet" disabled={busy !== undefined}
            onclick={() => run(["gateway", "install"], "Gateway installed.", "Installing the gateway. This can take a few minutes.")}>Install</button>
        {:else}
          <button class="btn-quiet" disabled={busy !== undefined || d.gatewayRunning} onclick={() => run(["gateway", "start"], "Gateway started.", "Starting the gateway.")}>Start</button>
          <button class="btn-quiet" disabled={busy !== undefined || !d.gatewayRunning} onclick={() => run(["gateway", "stop"], "Gateway stopped.", "Stopping the gateway.")}>Stop</button>
          <button class="btn-quiet" disabled={busy !== undefined} onclick={() => run(["gateway", "restart"], "Gateway restarted.", "Restarting the gateway.")}>Restart</button>
        {/if}
      </div>
      <div class="facts">
        {@render fact("State", gatewayWord)}
        {@render fact("Installed", d?.gatewayInstalled ? "Yes" : "No")}
        {@render fact("Answering", gw ? (gw.answering ? "Yes" : "No") : "–")}
        {@render fact("Port", String(gw?.port ?? d?.port ?? "–"))}
        {@render fact("Process", gw?.pid ? String(gw.pid) : "–")}
        {@render fact("Up for", gw?.startedAt ? span(app.now.getTime() / 1000 - gw.startedAt) : "–")}
        {@render fact("Kept up by", gw ? (gw.service ?? "Nothing") : "–")}
      </div>
      {#if gw?.serviceNote}
        <span class="t-meta c-muted">{gw.serviceNote}</span>
      {/if}
      {#if gw?.lastRestart}
        <span class="t-meta c-muted">Last restart {fmt.relative(new Date(gw.lastRestart.at * 1000), app.now)}: {gw.lastRestart.reason}</span>
      {/if}
    </div>

    <div class="panel col" style="gap:10px">
      <div class="row">
        <span class="t-section">Models</span>
        <span class="spacer"></span>
        <button class="btn-quiet" disabled={checking || !d?.gatewayRunning} onclick={() => checkModels()}>{checking ? "Checking…" : "Check all"}</button>
      </div>
      {#if models.length === 0}
        <span class="t-body c-muted">No models yet. Add a provider with models under Providers.</span>
      {:else}
        <table class="grid">
          <thead><tr><th>Model</th><th>Provider</th><th>Checked</th><th>Result</th><th></th></tr></thead>
          <tbody>
            {#each models as m (m)}
              {@const h = health(m)}
              <tr>
                <td class="truncate" style="max-width:260px">{m}</td>
                <td class="c-muted">{providerOf(m)}</td>
                <td class="c-muted tnum">{h ? fmt.relative(new Date(h.checkedAt * 1000), app.now) : "Never"}</td>
                <td>
                  <span class="row" style="gap:6px">
                    <StatusDot tone={!h ? "neutral" : h.ok ? "positive" : "negative"} />
                    <span>{!h ? "Not checked" : h.ok ? "Answering" : h.notServed ? "Not in the gateway" : h.answeredBy ? `Answered by ${h.answeredBy}` : "Not answering"}</span>
                  </span>
                </td>
                <td style="text-align:right">
                  <button class="btn-link" disabled={checkingOne !== undefined || !d?.gatewayRunning} onclick={() => checkOne(m)}>{checkingOne === m ? "Checking…" : "Check"}</button>
                </td>
              </tr>
            {/each}
          </tbody>
        </table>
      {/if}
    </div>

    <div class="panel col" style="gap:10px">
      <div class="row">
        <span class="t-section">Log</span>
        <span class="t-meta c-faint" style="margin-left:8px">last 40 lines</span>
        <span class="spacer"></span>
        <button class="btn-quiet" disabled={loadingLog} onclick={refreshGateway}>{loadingLog ? "Loading…" : "Refresh"}</button>
      </div>
      <pre class="preview log selectable">{log ?? ""}</pre>
    </div>
  {/if}
</Page>

{#snippet fact(label: string, value: string)}
  <div class="fact"><span class="t-meta c-muted">{label}</span><span class="t-strong truncate">{value}</span></div>
{/snippet}

<style>
  .tiles { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 12px; }
  .status-pill {
    display: inline-flex; align-items: center; gap: 6px; height: 26px; padding: 0 10px; border-radius: 999px;
    background: var(--raised); font-size: var(--t-meta); font-weight: 600; color: var(--text);
  }
  .tier { gap: 14px; }
  .two { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1fr); gap: 20px; }
  .sub-row { gap: 8px; padding-top: 12px; border-top: 1px solid var(--rule); }
  .night { flex-direction: row; gap: 8px; align-items: center; }
  .time { width: 124px; }
  .mchip {
    display: inline-flex; align-items: center; gap: 5px; height: 24px; padding: 0 4px 0 8px; max-width: 100%;
    font-size: var(--t-body); color: var(--text); background: var(--sheet);
    border: 1px solid var(--border); border-radius: 7px;
  }
  .mchip.plain { padding-right: 8px; background: var(--raised); border-color: var(--rule); }
  .mname { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .hdot { width: 6px; height: 6px; border-radius: 50%; flex: none; background: var(--faint); }
  .hdot.ok { background: var(--positive); }
  .hdot.bad { background: var(--negative); }
  .mbtn { background: none; border: 0; padding: 0 3px; color: var(--muted); font-size: 13px; line-height: 1; cursor: default; }
  .mbtn:disabled { opacity: 0.3; }
  .freq { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 12px; }
  .dim { opacity: 0.5; }
  .preview {
    margin: 0; padding: 10px; height: 220px; overflow: auto; white-space: pre-wrap;
    font: 11px var(--font-mono); color: var(--muted);
    background: var(--raised); border-radius: 8px;
  }
  .preview.log { white-space: pre; height: 260px; }
  .facts { display: flex; background: var(--raised); border-radius: 8px; padding: 10px 0; }
  .fact { flex: 1; display: flex; flex-direction: column; gap: 2px; padding: 0 14px; min-width: 0; }
  .fact + .fact { border-left: 1px solid var(--border); }
  .grid { width: 100%; border-collapse: collapse; font-size: var(--t-body); }
  .grid th { text-align: left; font-size: var(--t-meta); font-weight: 600; color: var(--muted); padding: 0 12px 6px 0; }
  .grid td { padding: 6px 12px 6px 0; border-top: 1px solid var(--rule); }
</style>
