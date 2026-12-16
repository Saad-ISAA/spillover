<script lang="ts">
  import { app } from "../lib/app.svelte";
  import { fmt, windowOf } from "../lib/fmt";
  import type { Account, SharingItem, WindowKind } from "../lib/types";
  import Page from "../components/Page.svelte";
  import Monogram from "../components/Monogram.svelte";
  import Pill from "../components/Pill.svelte";
  import StatusDot from "../components/StatusDot.svelte";
  import MeterBar from "../components/MeterBar.svelte";
  import Notice from "../components/Notice.svelte";
  import Icon from "../components/Icon.svelte";
  import Checkbox from "../components/Checkbox.svelte";
  import Modal from "../components/Modal.svelte";
  import Dropdown, { action, divider, type DropdownItem } from "../components/Dropdown.svelte";
  import AddAccount from "./AddAccount.svelte";

  let showingAdd = $state(false);
  let renaming = $state<string | undefined>(undefined);
  let newName = $state("");
  let confirmRemove = $state<Account | undefined>(undefined);
  let sharingOpen = $state<Record<string, boolean>>({});
  let sharing = $state<Record<string, SharingItem[]>>({});

  const assigned = $derived((app.state?.folders ?? []).some((f) => f.assigned));
  const done1 = $derived(app.accounts.length > 1);
  const done2 = $derived(done1 && app.accounts.filter((a) => !a.isDefault).every((a) => app.login(a.id)?.state === "loggedIn"));
  const steps = $derived([done1, done2, assigned, app.routingConnected]);

  function commitRename(a: Account) {
    const name = newName.trim();
    renaming = undefined;
    if (name && name !== a.name) void app.rename(a.id, name);
  }

  async function toggleSharing(a: Account) {
    sharingOpen[a.id] = !sharingOpen[a.id];
    if (sharingOpen[a.id]) sharing[a.id] = await app.sharing(a.id);
  }

  async function setShare(a: Account, item: string, on: boolean) {
    await app.share(item, a.id, on);
    sharing[a.id] = await app.sharing(a.id);
  }

  function capItems(a: Account, which: "week" | "session"): DropdownItem[] {
    return [
      action("No cap", () => app.setCap(a.id, which, undefined)),
      ...[50, 60, 70, 80, 90].map((p) => action(`${p}%`, () => app.setCap(a.id, which, p))),
    ];
  }
</script>

<Page title="Accounts" subtitle="Each account is a separate Claude login. Folders assigned to an account start every Claude session there.">
  {#snippet actions()}
    <button class="btn-primary" onclick={() => (showingAdd = true)}><Icon name="plus" size={13} stroke={2.6} />Add account</button>
  {/snippet}

  {#if app.isFirstRun}
    {@const complete = steps.filter(Boolean).length}
    <div class="panel" style="padding:20px">
      <div class="row" style="align-items:baseline">
        <span class="t-section">Getting started</span><span class="spacer"></span>
        <span class="t-meta c-muted tnum">{complete} of 4 done</span>
      </div>
      <MeterBar percent={(complete / 4) * 100} height={4} />
      <div class="col">
        {@render step(1, "Add an account for each Claude subscription", done1, () => (showingAdd = true), "Add account")}
        <div class="rule"></div>
        {@render step(2, "Log in to each account. A terminal window opens the official Claude login.", done2)}
        <div class="rule"></div>
        {@render step(3, "Assign project folders to accounts", assigned, () => (app.section = "folders"), "Go to Folders & bots")}
        <div class="rule"></div>
        {#if app.linux}
          {@render step(4, "Connect your terminals so claude follows your folders (an editor is optional)", app.routingConnected, () => (app.section = "setup"), "Go to Setup")}
        {:else}
          {@render step(4, "Connect VS Code so its Claude panel follows your folders", app.vscodeConnected, () => (app.section = "setup"), "Go to Setup")}
        {/if}
      </div>
    </div>
  {/if}

  <div class="col" style="gap:16px">
    {#each app.accounts as a (a.id)}{@render card(a)}{/each}
  </div>
</Page>

{#if showingAdd}<AddAccount onclose={() => (showingAdd = false)} />{/if}

{#if confirmRemove}
  {@const a = confirmRemove}
  <Modal width={380} onclose={() => (confirmRemove = undefined)}>
    <div class="col" style="gap:6px">
      <span class="t-section">Remove “{a.name}”?</span>
      <span class="t-body c-muted">Its folders go back to {app.defaultName}. The saved login stays until you log out.</span>
    </div>
    <div class="col" style="gap:8px">
      <button class="btn-quiet tone-negative wide" onclick={() => { void app.remove(a, false); confirmRemove = undefined; }}>Remove account</button>
      {#if a.configDir?.includes("/.spillover/profiles/")}
        <button class="btn-quiet tone-negative wide" onclick={() => { void app.remove(a, true); confirmRemove = undefined; }}>Remove account and its folder</button>
      {/if}
      <button class="btn-quiet wide" onclick={() => (confirmRemove = undefined)}>Cancel</button>
    </div>
  </Modal>
{/if}

{#snippet step(n: number, text: string, done: boolean, act?: () => void, label?: string)}
  <div class="row step">
    <span class="num" class:done>{#if done}<Icon name="check" size={11} stroke={3.4} color="var(--positive)" />{:else}<span class="fig">{n}</span>{/if}</span>
    <span class="t-body" style="color:{done ? 'var(--muted)' : 'var(--text)'}">{text}</span>
    <span class="spacer"></span>
    {#if !done && act}<button class="btn-quiet" onclick={act}>{label}</button>{/if}
  </div>
{/snippet}

{#snippet card(a: Account)}
  {@const login = app.login(a.id)}
  {@const twins = a.sameLoginAs.map((id) => app.account(id)?.name ?? id)}
  {@const change = app.loginChange(a.id)}
  <div class="panel" style="padding:20px">
    <div class="row" style="align-items:flex-start;gap:14px">
      <Monogram id={a.id} size={40} />
      <div class="col" style="gap:4px;flex:1;min-width:0">
        <div class="row" style="gap:8px">
          {#if renaming === a.id}
            <!-- svelte-ignore a11y_autofocus -->
            <input class="field" style="max-width:220px" bind:value={newName} autofocus
              onkeydown={(e) => { if (e.key === "Enter") commitRename(a); if (e.key === "Escape") renaming = undefined; }}
              onblur={() => commitRename(a)} />
          {:else}
            <span class="name">{a.name}</span>
          {/if}
          {#if login?.plan}<Pill text={login.plan} />{/if}
          {#if a.isDefault}<Pill text="Your normal login" />{/if}
        </div>
        <div class="row t-meta c-muted" style="gap:5px">
          {#if !login}
            <span class="spinner"></span><span>Checking login</span>
          {:else if login.state === "loggedIn"}
            <StatusDot tone="positive" /><span>{login.email ?? "Logged in"}</span>
          {:else if login.state === "loggedOut"}
            <StatusDot tone="warning" /><span>Not logged in</span>
          {:else}
            <StatusDot tone="negative" /><span class="truncate">{login.error}</span>
          {/if}
        </div>
        <div class="row" style="gap:6px">
          {#if login?.org}<span class="t-meta c-muted">{login.org}</span><span class="c-faint">·</span>{/if}
          <span class="mono c-faint truncate selectable" title={a.configDir ?? "~/.claude"}>{a.configDir ? fmt.shortFolder(a.configDir) : "~/.claude (Claude's default)"}</span>
        </div>
      </div>
      <div class="row" style="gap:8px">
        {#if login?.state === "loggedIn"}
          <Dropdown title="Login" look="chip" items={() => [action("Log in again…", () => app.logIn(a.id)), action("Log out", () => app.logOut(a.id))]} />
        {:else}
          <button class="btn-primary" onclick={() => app.logIn(a.id)}>Log in…</button>
        {/if}
        <Dropdown title="More" look="icon" items={() => {
          const items: DropdownItem[] = [
            action("Rename", () => { newName = a.name; renaming = a.id; }),
            action("Show folder in file manager", () => app.reveal(a.configDir ?? `${app.state?.home}/.claude`)),
          ];
          if (!a.isDefault) {
            items.push(action("Open a terminal on this account", () => app.openShell(a.id)));
            items.push(divider, action("Remove…", () => (confirmRemove = a)));
          }
          return items;
        }} />
      </div>
    </div>

    <div class="rule"></div>

    <div class="row" style="align-items:flex-start;gap:32px">
      <div class="col" style="gap:10px;width:280px;flex:none">
        <span class="t-meta-strong c-muted">Limits</span>
        {@render limitRow(a, "five_hour", "Session")}
        {@render limitRow(a, "seven_day", "Week")}
        {#if a.usage}
          <span class="t-meta c-faint">Reported {fmt.relative(new Date(a.usage.capturedAt), app.now)}</span>
        {:else}
          <span class="t-meta c-faint">{app.noLimitsText(a.id)}</span>
        {/if}
      </div>
      <div class="col" style="gap:8px;min-width:0;flex:1">
        <span class="t-meta-strong c-muted">Folders</span>
        {#if !a.folders.length}
          <span class="t-body c-muted">{a.isDefault ? "Every folder without an assignment." : "None yet. Assign one under Folders & bots."}</span>
        {/if}
        {#each a.folders as f (f)}
          <div class="row" style="gap:6px">
            <Icon name="folder" size={12} stroke={1.8} color="var(--faint)" />
            <span class="t-body truncate">{fmt.shortFolder(f)}</span>
          </div>
        {/each}
      </div>
    </div>

    {#if change}
      <Notice icon="warning" tone="warning" text="This account's Claude login changed from {change.from} to {change.to}. If that is wrong, log it in again with the right account.">
        {#snippet action()}<button class="btn-quiet" onclick={() => void app.confirmLogin(a.id)}>It's right</button>{/snippet}
      </Notice>
    {/if}

    {#if twins.length}
      <Notice icon="warning" tone="warning" text="Same Claude login as {twins.join(', ')}: these are one account, sharing one set of limits. Log one of them in to another Claude account." />
    {/if}

    {@render caps(a)}

    {#if !a.isDefault}
      <button class="disclosure" onclick={() => toggleSharing(a)} aria-expanded={!!sharingOpen[a.id]}>
        <span class="chev" class:open={sharingOpen[a.id]}><Icon name="chevron-right" size={10} stroke={2.6} color="var(--muted)" /></span>
        <span class="t-body c-muted">Shared from your normal setup</span>
      </button>
      {#if sharingOpen[a.id]}
        <div class="col" style="gap:8px;padding-top:0">
          <span class="t-meta c-muted">Linked items stay in sync with your normal ~/.claude. Logins, history and sessions are never shared; MCP servers that sign in through a browser ask once per account.</span>
          <div class="share-grid">
            {#each sharing[a.id] ?? [] as s (s.item)}
              <Checkbox label={s.label} checked={s.state === "linked"} disabled={!s.available}
                title={s.available ? (s.state === "local" ? "This account has its own copy; linking keeps a backup of it." : "") : "Not present in ~/.claude"}
                onchange={(on) => setShare(a, s.item, on)} />
            {/each}
          </div>
        </div>
      {/if}
    {/if}
  </div>
{/snippet}

{#snippet limitRow(a: Account, kind: WindowKind, label: string)}
  {@const w = windowOf(a, kind)}
  <div class="col" style="gap:4px">
    <div class="row" style="align-items:baseline;gap:8px">
      <span class="t-body">{label}</span>
      <span class="spacer"></span>
      <span class="fig" style="font-size:14px;font-weight:700">{w ? fmt.percent(w.used) : "–"}</span>
      {#if w}<span class="t-meta c-faint tnum">{w.used > 0 ? `resets ${fmt.moment(new Date(w.resetsAt), app.now)}` : "not started"}</span>{/if}
    </div>
    <MeterBar percent={w?.used} paceFraction={w?.forecast?.elapsedFraction} height={4} />
  </div>
{/snippet}

{#snippet caps(a: Account)}
  {@const five = windowOf(a, "five_hour")}
  {@const seven = windowOf(a, "seven_day")}
  {@const reached = [seven, five].find((w) => w?.capReached)}
  {@const anyCap = five?.cap !== undefined || seven?.cap !== undefined}
  <div class="col" style="gap:4px">
    <div class="row" style="gap:12px">
      <span class="t-body c-muted">Stop using it at</span>
      <Dropdown title="Week: {seven?.cap !== undefined ? `${seven.cap}%` : 'no cap'}" look="link" items={() => capItems(a, "week")} />
      <Dropdown title="5 hours: {five?.cap !== undefined ? `${five.cap}%` : 'no cap'}" look="link" items={() => capItems(a, "session")} />
    </div>
    {#if a.organization}
      <div class="row" style="gap:12px">
        <span class="t-body c-muted">Organization account</span>
        <Dropdown title={a.autoMovesAllowed ? "Auto may move chats here" : "Auto never moves chats here"} look="link" items={() => [
          action("Auto never moves chats here", () => app.setOrganizationMoves(a.id, false)),
          action("Auto may move chats here", () => app.setOrganizationMoves(a.id, true)),
        ]} />
      </div>
      <span class="t-meta c-faint">This account belongs to an organization; its admins may be able to read chats moved there. Moving a chat here yourself always asks first.</span>
    {/if}
    {#if reached}
      <span class="t-meta c-warning">At its {reached.kind === "seven_day" ? "weekly" : "5-hour"} cap: not used until it resets ({fmt.moment(new Date(reached.resetsAt), app.now)}); its paused chats resume then.</span>
    {:else if anyCap}
      <span class="t-meta c-faint">Auto picks another account at the cap; folders assigned to this one pause their chats until the window resets, then resume them.</span>
    {/if}
  </div>
{/snippet}

<style>
  .name { font-size: 17px; font-weight: 600; }
  .step { gap: 12px; padding: 10px 0; }
  .num { width: 22px; height: 22px; border-radius: 50%; border: 1.5px solid var(--border); display: flex; align-items: center; justify-content: center; font-size: 11px; color: var(--muted); flex: none; }
  .num.done { border-color: var(--positive); }
  .disclosure { display: flex; align-items: center; gap: 6px; background: none; border: 0; padding: 0; align-self: flex-start; }
  .chev { display: inline-flex; transition: transform 0.15s ease; }
  .chev.open { transform: rotate(90deg); }
  .share-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); gap: 6px 12px; }
  .wide { width: 100%; justify-content: center; height: 30px; }
  .spinner { width: 8px; height: 8px; border-radius: 50%; border: 1.5px solid var(--faint); border-top-color: transparent; animation: spin 0.8s linear infinite; }
  @keyframes spin { to { transform: rotate(360deg); } }
</style>
