<script lang="ts">
  // The tray panel. Reading order answers the glance question first: every account's room at
  // once, then where the chosen one is heading; then which folder uses which account.
  import { invoke } from "@tauri-apps/api/core";
  import { app } from "../lib/app.svelte";
  import { fmt, identityIndex, loadTone, outlookSentence, outlookTag, toneVar, urgent, windowOf, WARNING_THRESHOLD } from "../lib/fmt";
  import type { Account, OpenWindow, Section, WindowKind } from "../lib/types";
  import BrandMark from "../components/BrandMark.svelte";
  import Icon from "../components/Icon.svelte";
  import BannerView from "../components/BannerView.svelte";
  import Notice from "../components/Notice.svelte";
  import SectionHeader from "../components/SectionHeader.svelte";
  import Monogram from "../components/Monogram.svelte";
  import DualRing from "../components/DualRing.svelte";
  import Segmented from "../components/Segmented.svelte";
  import AccountMenu from "../components/AccountMenu.svelte";
  import AssignFolderMenu from "../components/AssignFolderMenu.svelte";
  import AppIcon from "../components/AppIcon.svelte";
  import PaceChart from "../charts/PaceChart.svelte";

  let chartKind = $state<WindowKind>("seven_day");

  function footnote(a: Account): string {
    const login = app.login(a.id);
    if (login?.state === "loggedOut") return "Not logged in";
    if (login?.state === "error") return "Login check failed";
    const five = windowOf(a, "five_hour");
    if (five && five.used > 0 && new Date(five.resetsAt) > app.now) return `frees in ${fmt.countdown(new Date(five.resetsAt), app.now)}`;
    if (!login || a.id in app.checkingLimits) return "checking…";
    return login.plan ?? (a.isDefault ? "Your normal login" : "");
  }

  function open(section: Section) {
    void invoke("show_main", { section });
  }

  const focus = $derived(app.focus);
  const editorWarning = $derived(app.editorWarning);
  /** Linux: nothing routes Claude yet (terminals are the main connection there). */
  const terminalsWarning = $derived(!!app.state && app.linux && !app.routingConnected);
  const stale = $derived(app.staleSessions.length);
  const windows = $derived(app.state?.openWindows ?? []);
  const sessionsByPid = $derived(new Map((app.state?.sessions ?? []).map((s) => [s.pid, s])));

  /** Assigned folders first, then recent editor folders that are not assigned. */
  const folderRows = $derived.by(() => {
    const open = new Set(windows.map((w) => w.folder));
    const folders = app.state?.folders ?? [];
    const assigned = folders.filter((f) => f.assigned && !open.has(f.path)).map((f) => f.path);
    const recent = folders.filter((f) => f.recent && !f.assigned && !open.has(f.path)).map((f) => f.path);
    return [...assigned, ...recent].slice(0, 6);
  });
  const moreFolders = $derived((app.state?.folders ?? []).filter((f) => f.assigned || f.recent).length > folderRows.length + windows.length);

  const pw = $derived(windowOf(focus, chartKind));
  const pf = $derived(pw?.forecast);
  const chartColor = $derived(pf ? `var(--${loadTone(pf.outlook === "runsOut" ? Math.max(pf.used, 85) : pf.used)})` : "var(--data)");
  const emptyText = $derived(focus ? app.noLimitsText(focus.id, focus.name) : "No limits reported for this account yet.");
</script>

<div class="pop">
  <header>
    <BrandMark size={18} />
    <span class="t-strong">Spillover</span>
    <span class="spacer"></span>
    {#if app.state?.lastCapture}
      <span class="t-meta c-faint" title="When Claude last reported limits for any account">Limits {fmt.relative(new Date(app.state.lastCapture), app.now)}</span>
    {/if}
    <button class="icon-btn" title="Refresh logins, limits and sessions" aria-label="Refresh" onclick={() => app.refreshAll()}><Icon name="refresh" size={13} stroke={2.4} /></button>
    <button class="icon-btn" title="Open Spillover" aria-label="Open Spillover" onclick={() => open("overview")}><Icon name="window" size={14} stroke={2} /></button>
  </header>

  <div class="scroll">
    <div class="content">
      {#if app.banner || app.trouble || editorWarning || terminalsWarning || stale > 0}
        <div class="col" style="gap:6px">
          <BannerView />
          {#if stale > 0}
            <Notice icon="cycle" tone="warning" text="{fmt.plural(stale, 'chat')} still on its old account. Move it, and it continues on the new one with its history.">
              {#snippet action()}<button class="btn-link" onclick={() => open("sessions")}>Move</button>{/snippet}
            </Notice>
          {/if}
          {#if terminalsWarning}
            <Notice icon="bolt" tone="warning" text="Terminals are not connected, so claude in them uses your normal account.">
              {#snippet action()}<button class="btn-link" onclick={() => open("setup")}>Set up</button>{/snippet}
            </Notice>
          {/if}
          {#if editorWarning}
            <Notice icon="bolt" tone="warning" text="{editorWarning.name} is not connected, so its Claude panel uses your normal account.">
              {#snippet action()}<button class="btn-link" onclick={() => open("setup")}>Set up</button>{/snippet}
            </Notice>
          {/if}
        </div>
      {/if}

      <div class="col" style="gap:8px">
        <SectionHeader title="Accounts">
          {#snippet trailing()}<button class="btn-link" onclick={() => open("accounts")}>Add…</button>{/snippet}
        </SectionHeader>
        <div class="tiles" style="grid-template-columns:repeat({app.accounts.length > 1 ? 2 : 1}, 1fr)">
          {#each app.accounts as a (a.id)}{@render tile(a)}{/each}
        </div>
      </div>

      {#if focus}
        <div class="pace">
          <div class="row" style="gap:6px">
            <Monogram id={focus.id} size={18} />
            <span class="t-strong truncate">Pace · {focus.name}</span>
            <span class="spacer"></span>
            <Segmented options={[{ value: "seven_day", title: "Week" }, { value: "five_hour", title: "Session" }]} value={chartKind} onchange={(v) => (chartKind = v as WindowKind)} />
          </div>
          {#if pw}
            {#if pf}
              {@const s = outlookSentence(pf, chartKind, app.now)}
              <span class="t-body" style="color:{s.tone === 'neutral' ? 'var(--muted)' : toneVar(s.tone)}">{s.text}</span>
            {/if}
            <PaceChart window={pw} points={focus.history} now={app.now} height={116} compact />
            <div class="legend">
              {@render legend(undefined, "used", chartColor)}
              {@render legend("2 3", "even pace", "var(--faint)")}
              {@render legend("4 3", "forecast", chartColor)}
            </div>
          {:else}
            <div class="empty t-meta c-muted">{emptyText}</div>
          {/if}
        </div>
      {/if}

      {#if windows.length}
        <div class="col" style="gap:6px">
          <SectionHeader title="Open now">
            {#snippet trailing()}<span class="t-meta c-faint">{fmt.plural(windows.reduce((n, w) => n + w.pids.length, 0), "chat")}</span>{/snippet}
          </SectionHeader>
          <div class="col">
            {#each windows.slice(0, 4) as w, i (w.folder)}
              {#if i > 0}<div class="rule"></div>{/if}
              {@render openLine(w)}
            {/each}
          </div>
          {#if windows.length > 4}<button class="btn-link left" onclick={() => open("sessions")}>All {windows.length} open folders</button>{/if}
        </div>
      {/if}

      <div class="col" style="gap:6px">
        <SectionHeader title={windows.length ? "Other folders" : "Folders"}>
          {#snippet trailing()}<AssignFolderMenu label="Assign…" />{/snippet}
        </SectionHeader>
        {#if folderRows.length === 0}
          <span class="t-meta c-muted">{app.linux ? "Run claude in a project folder, or choose Assign to give a folder its own account." : "Open a project in VS Code, or choose Assign to give a folder its own account."}</span>
        {/if}
        <div class="col">
          {#each folderRows as f, i (f)}
            {#if i > 0}<div class="rule"></div>{/if}
            <div class="line">
              <div class="col" style="gap:1px;min-width:0;flex:1">
                <span class="t-body truncate">{fmt.folderName(f)}</span>
                <span class="t-meta c-faint truncate">{fmt.parentFolder(f)}</span>
              </div>
              <AccountMenu folder={f} />
            </div>
          {/each}
        </div>
        {#if moreFolders}<button class="btn-link left" onclick={() => open("folders")}>All folders</button>{/if}
      </div>
    </div>
  </div>

  <div class="rule"></div>
  <footer>
    <button class="btn-link" style="font-size:var(--t-meta)" onclick={() => open("overview")}>Open Spillover</button>
    <span class="spacer"></span>
    <button class="quit t-meta" onclick={() => invoke("quit")}>Quit Spillover</button>
  </footer>
</div>

{#snippet tile(a: Account)}
  {@const selected = a.id === focus?.id}
  {@const five = windowOf(a, "five_hour")}
  {@const seven = windowOf(a, "seven_day")}
  {@const u = urgent(a)}
  {@const tag = u ? outlookTag(u.forecast, u.window.kind, app.now) : undefined}
  {@const hue = identityIndex(app.accounts, a.id)}
  {@const login = app.login(a.id)}
  <button class="tile" class:selected onclick={() => (app.focusedProfileId = a.id)}
    title={login?.state === "loggedIn" ? (login.email ?? "Logged in") : login?.state === "loggedOut" ? "Not logged in" : (login?.error ?? "Checking login…")}
    style="--hue-tint:var(--id{hue}-tint);--hue-ink:var(--id{hue}-ink)">
    <div class="row" style="gap:6px">
      <Monogram id={a.id} size={18} />
      <span class="t-strong truncate">{a.name}</span>
      <span class="spacer"></span>
      {#if a.running > 0}
        <span class="row live" title="{fmt.plural(a.running, 'chat')} running on this account"><span class="dot"></span><span class="t-meta c-muted tnum">{a.running}</span></span>
      {/if}
    </div>
    <div class="row" style="gap:10px">
      <DualRing session={five?.used} week={seven?.used} size={54} />
      <div class="col" style="gap:2px;min-width:0">
        {@render figure("Session", five?.used)}
        {@render figure("Week", seven?.used)}
        {#if tag}
          <span class="foot" style="color:{toneVar(tag.tone)};font-weight:600">{tag.text}</span>
        {:else}
          <span class="foot c-faint">{footnote(a)}</span>
        {/if}
      </div>
    </div>
  </button>
{/snippet}

{#snippet figure(label: string, value: number | undefined)}
  <div class="row" style="gap:4px;align-items:baseline">
    <span class="fig-label">{label}</span>
    <span class="fig" style="font-size:14px;font-weight:700;color:{value === undefined ? 'var(--faint)' : value >= WARNING_THRESHOLD ? `var(--${loadTone(value)})` : 'var(--text)'}">{value === undefined ? "–" : fmt.percent(value)}</span>
  </div>
{/snippet}

{#snippet legend(dash: string | undefined, label: string, color: string)}
  <span class="row" style="gap:4px">
    <svg width="12" height="8" aria-hidden="true"><line x1="0" y1="4" x2="12" y2="4" stroke={color} stroke-width={dash ? 1.5 : 2} stroke-dasharray={dash ?? ""} /></svg>
    <span style="font-size:10px;color:var(--faint)">{label}</span>
  </span>
{/snippet}

{#snippet openLine(w: OpenWindow)}
  {@const sessions = w.pids.map((p) => sessionsByPid.get(p)).filter((s) => !!s)}
  {@const ids = [...new Set(sessions.map((s) => s!.actualProfileId).filter((x): x is string => !!x))].sort()}
  {@const staleHere = sessions.filter((s) => s!.state === "stale")}
  {@const names = [...new Set(sessions.map((s) => app.account(s!.actualProfileId)?.name).filter((x): x is string => !!x))].sort()}
  <div class="line">
    <div class="marks">
      {#each ids.slice(0, 2) as id}<Monogram {id} size={20} />{/each}
      {#if !ids.length}<Icon name="question" size={16} color="var(--faint)" />{/if}
    </div>
    <div class="col" style="gap:1px;min-width:0;flex:1">
      <div class="row" style="gap:5px">
        <AppIcon editor={sessions[0]?.editor} size={14} />
        <span class="t-body truncate">{fmt.folderName(w.folder)}</span>
      </div>
      {#if staleHere.length}
        <div class="row" style="gap:6px">
          <span class="t-meta c-warning">{fmt.plural(staleHere.length, "chat")} on the old account</span>
          <button class="btn-link" onclick={() => staleHere.forEach((s) => app.restartOnAssignedAccount(s!.pid))}>Move now</button>
        </div>
      {:else}
        <span class="t-meta c-muted truncate">{fmt.plural(sessions.length, "chat")} · {names.length ? names.join(", ") : "unknown account"}</span>
      {/if}
    </div>
    <AccountMenu folder={w.folder} />
  </div>
{/snippet}

<style>
  .pop { height: 100%; display: flex; flex-direction: column; background: var(--sheet); }
  header { display: flex; align-items: center; gap: 8px; padding: 10px 12px; flex: none; }
  .scroll { flex: 1; overflow-y: auto; min-height: 0; }
  .content { padding: 4px 16px 16px; display: flex; flex-direction: column; gap: 18px; }
  footer { display: flex; align-items: center; padding: 10px 16px; flex: none; }
  .quit { background: none; border: 0; padding: 0; color: var(--muted); }
  .tiles { display: grid; gap: 8px; }
  .tile {
    text-align: left; padding: 10px; border-radius: 11px; display: flex; flex-direction: column; gap: 8px; min-width: 0;
    background: color-mix(in srgb, var(--hue-tint) 50%, transparent); border: 1px solid color-mix(in srgb, var(--border) 60%, transparent);
  }
  .tile:hover { background: color-mix(in srgb, var(--hue-tint) 75%, transparent); }
  .tile.selected {
    background: color-mix(in srgb, var(--hue-tint) 75%, transparent);
    border: 1.5px solid color-mix(in srgb, var(--hue-ink) 70%, transparent); padding: 9.5px;
  }
  .fig-label { font-size: 11px; font-weight: 500; color: var(--muted); }
  .foot { font-size: 11px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .live { gap: 3px; }
  .dot { width: 6px; height: 6px; border-radius: 50%; background: var(--positive); }
  .pace { padding: 14px; background: var(--raised); border-radius: 12px; display: flex; flex-direction: column; gap: 10px; }
  .legend { display: flex; gap: 12px; }
  .empty { min-height: 60px; display: flex; align-items: center; justify-content: center; }
  .line { display: flex; align-items: center; gap: 8px; padding: 6px 0; }
  .marks { display: flex; width: 26px; flex: none; }
  .marks :global(.mono-gram + .mono-gram) { margin-left: -6px; }
  .left { align-self: flex-start; }
</style>
