<script lang="ts">
  import type { Snippet } from "svelte";
  import { app } from "../lib/app.svelte";
  import { fmt } from "../lib/fmt";
  import type { EditorState } from "../lib/types";
  import Page from "../components/Page.svelte";
  import Pill from "../components/Pill.svelte";
  import StatusDot from "../components/StatusDot.svelte";
  import Switch from "../components/Switch.svelte";
  import Segmented from "../components/Segmented.svelte";
  import Monogram from "../components/Monogram.svelte";
  import Icon from "../components/Icon.svelte";
  import AppIcon from "../components/AppIcon.svelte";
  import Modal from "../components/Modal.svelte";

  let confirmUndo = $state(false);
  let mcpName = $state("");
  let mcpUrl = $state("");
  const mcp = $derived(app.state?.mcpLogins);
  let replaceTarget = $state<EditorState | undefined>(undefined);

  const setup = $derived(app.state?.setup);
  const policy = $derived(app.state?.policy);
  const editors = $derived((setup?.editors ?? []).filter((e) => e.status !== "notFound"));
  const shellFiles = $derived(fmt.list(setup?.shellFiles ?? ["~/.bashrc"]));
  const linux = $derived(app.platform === "linux");

  function move(index: number, delta: number) {
    const ids = [...(policy?.order ?? [])];
    const j = index + delta;
    if (j < 0 || j >= ids.length) return;
    [ids[index], ids[j]] = [ids[j], ids[index]];
    void app.setPolicy("order", ids.join(","));
  }
</script>

<Page title="Setup" subtitle="Connect the tools that start Claude. Every change is backed up and can be undone here.">
  {#if linux}
    {@render settingRow("Terminals", `Connect these first. Adds a small block to ${shellFiles} that puts Spillover's claude first on your PATH, so claude in any terminal uses the account assigned to its folder.`, terminals)}

    {@render settingRow("Editors", "Optional. Connect an editor only if you use its Claude panel. Sets one user setting, claudeCode.claudeProcessWrapper; nothing else is touched, and a backup is kept.", editorsControls)}
  {:else}
    {@render settingRow("Editors", "Sets one user setting, claudeCode.claudeProcessWrapper, so every new Claude chat starts in the account assigned to its folder. Nothing else is touched, and a backup is kept.", editorsControls)}

    {@render settingRow("Terminals", `Adds a small block to ${shellFiles} that puts Spillover's claude first on your PATH, so claude in any terminal, including VS Code's, uses the folder's account.`, terminals)}
  {/if}

  {@render settingRow("Auto", "Folders set to Auto stay on one account until it reaches the threshold, then switch to the account with the most room (session and week limits both count).", auto)}

  {#if setup?.herdr?.found}
    {@render settingRow("Herdr", "Herdr keeps terminals alive and can type into them. With this on, Spillover reaches chats in Herdr terminals through its hc command: it starts them again there on another account, with their history, and types the resume message.", herdr)}
  {/if}

  {@render settingRow("MCP logins", "Sign in to an MCP server once for this computer instead of once per account. Spillover runs it through mcp-remote, keeps the sign-in in one place, and gives it to every chat on every account.", mcpLogins)}

  {#if setup?.usageTimer !== undefined}
    {@render settingRow("Background refresh", "Keeps every account's limits fresh while this window is closed, the way /usage does. No message is sent.", timer)}
  {/if}

  {@render settingRow("Limit tracking", "Each account records its limits through its Claude statusline. Your own statusline keeps working.", tracking)}

  {@render settingRow("Preferences", "How Spillover behaves on this computer.", prefs)}

  {@render settingRow("Helpers", "Small programs Spillover runs in place of claude.", helpers)}

  {@render settingRow("Undo everything", `Restores your editor settings and ${shellFiles}, turns off limit tracking and removes the helpers. Accounts, their logins and folder assignments are kept.`, undo)}
</Page>

{#if confirmUndo}
  <Modal width={380} onclose={() => (confirmUndo = false)}>
    <div class="col" style="gap:6px">
      <span class="t-section">Undo every change Spillover made?</span>
      <span class="t-body c-muted">Editor settings and {shellFiles} go back to how they were. Accounts and folder assignments stay.</span>
    </div>
    <div class="row" style="gap:8px">
      <span class="spacer"></span>
      <button class="btn-quiet" onclick={() => (confirmUndo = false)}>Cancel</button>
      <button class="btn-quiet tone-negative" onclick={() => { confirmUndo = false; void app.uninstallEverything(); }}>Undo all changes</button>
    </div>
  </Modal>
{/if}

{#if replaceTarget}
  {@const e = replaceTarget}
  <Modal width={400} onclose={() => (replaceTarget = undefined)}>
    <div class="col" style="gap:6px">
      <span class="t-section">Replace the existing wrapper?</span>
      <span class="t-body c-muted">Another tool already set claudeCode.claudeProcessWrapper. Spillover will remember it and put it back if you disconnect.</span>
    </div>
    <div class="row" style="gap:8px">
      <span class="spacer"></span>
      <button class="btn-quiet" onclick={() => (replaceTarget = undefined)}>Cancel</button>
      <button class="btn-quiet tone-negative" onclick={() => { replaceTarget = undefined; void app.connect(e.id, e.name, true); }}>Replace (restored when you disconnect)</button>
    </div>
  </Modal>
{/if}

{#snippet settingRow(title: string, detail: string, controls: Snippet)}
  <div class="setting">
    <div class="srow">
      <div class="col" style="gap:4px;width:260px;flex:none">
        <span class="t-section">{title}</span>
        <span class="t-meta c-muted">{detail}</span>
      </div>
      <div class="controls">{@render controls()}</div>
    </div>
    <div class="rule"></div>
  </div>
{/snippet}

{#snippet switchLine(label: string, on: boolean, set: (on: boolean) => void)}
  <div class="row" style="padding:8px 0">
    <span class="t-body">{label}</span>
    <span class="spacer"></span>
    <Switch checked={on} {label} onchange={set} />
  </div>
{/snippet}

<style>
  .setting { display: flex; flex-direction: column; }
  .srow { display: flex; gap: 32px; align-items: flex-start; padding-bottom: 24px; }
  .controls { flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 10px; padding: 14px; background: var(--raised); border-radius: 10px; }
</style>

{#snippet editorsControls()}
  <div class="col">
    {#if !editors.length}<span class="t-body c-muted">No VS Code family editor found on this computer.</span>{/if}
    {#each editors as e, i (e.id)}
      {#if i > 0}<div class="rule"></div>{/if}
      <div class="row" style="gap:10px;padding:8px 0">
        <AppIcon editor={e.id} size={26} />
        <div class="col" style="gap:1px;flex:1;min-width:0">
          <span class="t-body">{e.name}</span>
          {#if e.contract === "extensionNotFound"}
            <span class="t-meta c-faint">Claude extension not installed</span>
          {:else if e.contract === "wrapperSettingMissing"}
            <span class="t-meta c-negative">Claude {e.extensionVersion ?? ""} no longer offers the wrapper setting: routing stops</span>
          {:else if e.contract}
            <span class="t-meta c-faint">Claude {e.extensionVersion ?? ""}</span>
          {/if}
        </div>
        {#if e.status === "connected"}
          <Pill text="Connected" tone="positive" />
          <button class="btn-quiet" onclick={() => app.disconnect(e.id, e.name)}>Disconnect</button>
        {:else if e.status === "notConnected"}
          <button class={linux ? "btn-quiet" : "btn-primary"} onclick={() => app.connect(e.id, e.name)}>Connect</button>
        {:else}
          <Pill text="Another wrapper set" tone="warning" title={e.otherWrapper} />
          <button class="btn-quiet" onclick={() => (replaceTarget = e)}>Replace…</button>
        {/if}
      </div>
    {/each}
  </div>
  <span class="t-meta c-faint">After connecting, start a new Claude chat (or reload the window). Open chats keep their account.</span>
{/snippet}

{#snippet terminals()}
  {#if linux}
    <div class="row" style="gap:10px;padding:8px 0">
      <Icon name="terminal" size={20} stroke={1.8} />
      <div class="col" style="gap:1px;flex:1;min-width:0">
        <span class="t-body">Terminals</span>
        <span class="t-meta c-faint">{app.terminalsConnected ? "claude in new terminal windows follows your folders" : "claude in terminals uses your normal account"}</span>
      </div>
      {#if app.terminalsConnected}
        <Pill text="Connected" tone="positive" />
        <button class="btn-quiet" onclick={() => app.setShell(false)}>Disconnect</button>
      {:else}
        <button class="btn-primary" onclick={() => app.setShell(true)}>Connect</button>
      {/if}
    </div>
    <span class="t-meta c-faint">After connecting, open a new terminal window. Chats already running keep their account.</span>
  {:else}
    {@render switchLine("Route claude in new terminal windows", setup?.shellConnected ?? false, (on) => app.setShell(on))}
  {/if}
{/snippet}

{#snippet auto()}
  <div class="col">
    <span class="t-meta-strong c-muted" style="padding-bottom:4px">Order when accounts have equal room</span>
    {#each policy?.order ?? [] as id, i (id)}
      {@const a = app.account(id)}
      {#if i > 0}<div class="rule"></div>{/if}
      <div class="row" style="gap:10px;padding:4px 0">
        <span class="fig c-faint" style="width:14px;font-size:11px;font-weight:700">{i + 1}</span>
        <Monogram {id} size={20} />
        <span class="t-body">{a?.name ?? id}</span>
        <span class="spacer"></span>
        {#if policy?.unavailable.includes(id)}
          <Pill text="Not logged in, skipped" tone="warning" />
        {:else if a?.usage}
          <span class="t-meta tnum" style="color:{a.usage.outOfRoom ? 'var(--warning)' : 'var(--faint)'}">{fmt.percent(a.usage.peak)}</span>
        {/if}
        <button class="icon-btn" title="Prefer {a?.name} earlier" disabled={i === 0} onclick={() => move(i, -1)}><Icon name="chevron-up" size={13} stroke={2.4} /></button>
        <button class="icon-btn" title="Prefer {a?.name} later" disabled={i === (policy?.order.length ?? 0) - 1} onclick={() => move(i, 1)}><Icon name="chevron-down" size={13} stroke={2.4} /></button>
      </div>
    {/each}
  </div>
  <div class="rule"></div>
  <div class="row">
    <span class="t-body">Move on when an account reaches</span>
    <span class="spacer"></span>
    <Segmented options={[{ value: 80, title: "80%" }, { value: 90, title: "90%" }, { value: 95, title: "95%" }]} value={Math.round(policy?.threshold ?? 90)} onchange={(v) => app.setPolicy("threshold", String(v))} />
  </div>
  <span class="t-meta c-faint">When picking the next account, Auto also skips one forecast to run out within {Math.round(policy?.runOutMinutes ?? 30)} minutes.</span>
  {@render switchLine("Move open chats automatically", policy?.moveOpenChats ?? false, (on) => app.setPolicy("move-chats", on ? "on" : "off"))}
  <span class="t-meta c-faint">{linux
    ? "A chat in a Herdr terminal is started again there on the new account, with its history. A chat in an editor panel stays in its panel; its next message runs on the new account."
    : "A moved chat stays in its panel; its next message runs on the new account."}</span>
  <div class="rule"></div>
  {@render switchLine("Resume chats automatically", policy?.resumeChats ?? false, (on) => app.setPolicy("resume-chats", on ? "on" : "off"))}
  <span class="t-meta c-faint">{linux
    ? "A minute after a chat's usage limit resets (or, in an Auto folder, once another account has room), Spillover types \"please resume all work\" into the chat, if it runs in a Herdr terminal (turn on Herdr below). Other chats get a Continue button under Sessions."
    : "A minute after a chat's usage limit resets (or, in an Auto folder, once another account has room), Spillover types \"please resume all work\" into that chat in its VS Code window, or in its Herdr terminal."}</span>
{/snippet}

{#snippet mcpLogins()}
  {#each mcp?.servers ?? [] as s (s.name)}
    <div class="row" style="gap:10px;padding:6px 0">
      <div class="col" style="gap:1px;flex:1;min-width:0">
        <span class="t-body">{s.name}</span>
        <span class="t-meta c-faint truncate">{s.address}</span>
      </div>
      {#if s.signedIn}
        <Pill text="Signed in" tone="positive" />
        <button class="btn-quiet" onclick={() => app.mcp(["logout", s.name], `Signed ${s.name} out.`)}>Sign out</button>
      {:else}
        <button class="btn-primary" onclick={() => app.mcpLogin(s.name)}>Sign in</button>
      {/if}
      <button class="btn-quiet tone-negative" onclick={() => app.mcp(["remove", s.name, "--forget"], `Removed ${s.name}.`)}>Remove</button>
    </div>
  {/each}
  {#if mcp?.candidates?.length}
    <span class="t-meta-strong c-muted" style="padding-top:4px">In your normal setup</span>
    {#each mcp.candidates as c (c.name)}
      <div class="row" style="gap:10px;padding:4px 0">
        <div class="col" style="gap:1px;flex:1;min-width:0">
          <span class="t-body">{c.name}</span>
          <span class="t-meta c-faint truncate">{c.address}</span>
        </div>
        <button class="btn-quiet" onclick={() => app.mcp(["share", c.name], `${c.name} now signs in once for every account. Sign it in next.`)}>Use for every account</button>
      </div>
    {/each}
  {/if}
  <div class="row" style="gap:8px;padding-top:4px">
    <input class="field" style="width:120px" placeholder="name" bind:value={mcpName} />
    <input class="field" style="flex:1" placeholder="https://example.com/mcp" bind:value={mcpUrl} />
    <button class="btn-quiet" disabled={!mcpName.trim() || !mcpUrl.trim()} onclick={async () => { await app.mcp(["add", mcpName.trim(), mcpUrl.trim()], `Added ${mcpName.trim()}. Sign it in next.`); mcpName = ""; mcpUrl = ""; }}>Add</button>
  </div>
  <span class="t-meta c-faint">Needs Node.js. Chats already open get a new sign-in when they start again.</span>
{/snippet}

{#snippet herdr()}
  {@render switchLine("Move and resume chats in Herdr terminals", setup?.herdr?.on ?? false, (on) => app.setHerdr(on))}
  <span class="t-meta c-faint">{app.terminalsConnected
    ? "New chats in Herdr terminals get an id when they start, so Spillover can find them later. Chats started before this was on keep their account until you start them again."
    : "Connect terminals above too: a chat started again on another account runs through Spillover's claude."}</span>
{/snippet}

{#snippet timer()}
  {@render switchLine("Refresh limits every 15 minutes", setup?.usageTimer ?? false, (on) => app.setUsageTimer(on))}
  <span class="t-meta c-faint">Installs a systemd user timer (spillover-usage.timer). Remove it here or with spillover uninstall.</span>
{/snippet}

{#snippet tracking()}
  <div class="col">
    {#each app.accounts as a, i (a.id)}
      {#if i > 0}<div class="rule"></div>{/if}
      <div class="row" style="gap:10px;padding:8px 0">
        <Monogram id={a.id} size={20} />
        <span class="t-body">{a.name}</span>
        <span class="spacer"></span>
        <Switch checked={a.statusline} label="Limit tracking for {a.name}" onchange={(on) => app.setStatusline(a.id, on)} />
      </div>
    {/each}
  </div>
{/snippet}

{#snippet prefs()}
  <div class="col">
    <div class="row" style="padding:8px 0">
      <span class="t-body">Appearance</span>
      <span class="spacer"></span>
      <Segmented options={[{ value: "system", title: "System" }, { value: "light", title: "Light" }, { value: "dark", title: "Dark" }]} value={app.appearance} onchange={(v) => app.setAppearance(v as typeof app.appearance)} />
    </div>
    <div class="rule"></div>
    {@render switchLine("Show the fullest limit next to the tray icon", app.showPercentInTray, (on) => app.setShowPercentInTray(on))}
  </div>
{/snippet}

{#snippet helpers()}
  <div class="row" style="gap:6px">
    <StatusDot tone={setup?.launcherInstalled ? "positive" : "neutral"} />
    <span class="t-body">{setup?.launcherInstalled ? "Installed in ~/.spillover/bin" : "Installed automatically when you connect something"}</span>
  </div>
  <span class="t-meta c-faint">Emergency switch: set SPILLOVER_BYPASS=1 to run Claude without any routing.</span>
{/snippet}

{#snippet undo()}
  <button class="btn-quiet tone-negative" style="align-self:flex-start" onclick={() => (confirmUndo = true)}>Undo all changes…</button>
{/snippet}
