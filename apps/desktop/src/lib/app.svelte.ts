// What the windows show, loaded from the `spillover` program, and the actions their buttons take.
// Mirrors the macOS app's AppModel, but every read and every change goes through the program:
// no file is read and no decision is made here.

import { onScreen } from "./windows";
import { single } from "./single";
import { ANSWER_WITHIN, PANEL_ASKS_AFTER_MS, RESUME_TURN_MS } from "./limits";
import { invoke } from "@tauri-apps/api/core";
import { emit, listen } from "@tauri-apps/api/event";
import { ask, open as openDialog } from "@tauri-apps/plugin-dialog";
import { fmt } from "./fmt";
import { orcaChangeResult } from "./orca";
import { connectArgs, connectResult, moveResult } from "./connections";
import { autoArgs } from "./autoAccounts";
import { OPEN_CHATS, leaveOutArgs } from "./folderServers";
import { folderAccountsArgs, folderModelArgs } from "./folderModel";
import { refreshedElsewhere } from "./limitsRefresh";
import { resumesAutomatically, resumesDueChats } from "./autoResume";
import { askTab, dropTab, newTab, tabAnswer, tabArgs, tabFolders, takeTab, type FolderTabState } from "./folderTab";
import type {
  Account, DelegateGatewayStatus, DelegateUsageRow, HealthCheck, Login, MoveReport, PrepareReport, Resolution, ResumeCheck, ResumeReport, RunsOn, Section, SharingItem, StateReport, TierAccounts, UsageSummary,
  MediaKind, MediaResult, OrcaStatus, ConnectionReport, ConnectionTool, FolderServersAnswer,
} from "./types";

interface CliOutput { ok: boolean; code: number; stdout: string; stderr: string; timedOut?: boolean }

export interface Banner { id: number; kind: "info" | "success" | "error"; text: string }

export type Appearance = "system" | "light" | "dark";

/** Which window this copy of the state drives. Only the main window (always running, often
 *  hidden) checks limits; it tells the menu which accounts are being checked. */
export type View = "main" | "popover";

/** Limits checks, like the macOS app: a full check every 3 minutes (every 6th tick), and in
 *  between only limits Claude saved by itself (cheap: nothing is run). */
const LIMITS_EVERY_TICKS = 6;
const LIMITS_EVENT = "spillover://limits";
const LIMITS_STALE_EVENT = "spillover://limits-if-stale";
/** The main window's answers, for the panel: one window asks, both show. */
const SHARE_EVENT = "spillover://share";
/** Token totals come from the chats' logs: every ten minutes is plenty (every 20th tick, give or
 *  take half a one). */
const USAGE_EVERY_MS = 10 * 60_000 - 15_000;

/** The repeated questions besides the state, and what each one is doing. */
type Repeated = "chats" | "limits" | "saved" | "usage" | "logins" | "resume";
const DOING: Record<Repeated, string> = {
  chats: "Looking for chats that can continue",
  limits: "Checking limits",
  saved: "Reading the limits Claude saved",
  usage: "Counting tokens",
  logins: "Checking logins",
  resume: "Resuming a chat",
};

/** What the panel shows, as the main window has it. */
interface Shared {
  /** With how long ago it was asked for (not a time of day: the clock can be set back). */
  state: StateReport;
  askedAgo: number;
  loadError?: string;
  problems: Partial<Record<Repeated, string>>;
  logins: Record<string, Login>;
  dueChats: Record<string, true>;
}

/** `within`: seconds, only for the questions in ANSWER_WITHIN. */
async function cli(args: string[], stdin?: string, within?: number): Promise<CliOutput> {
  try {
    return await invoke<CliOutput>("run_cli", { args, stdin: stdin ?? null, limitSeconds: within ?? null });
  } catch (e) {
    return { ok: false, code: -1, stdout: "", stderr: String(e) };
  }
}

function failure(out: CliOutput): string {
  const text = (out.stderr || out.stdout).trim().replace(/^error:\s*/, "");
  return text || `spillover exited with ${out.code}`;
}

async function cliJSON<T>(args: string[], within?: number): Promise<T> {
  return parsed(await cli(args, undefined, within));
}

function parsed<T>(out: CliOutput): T {
  if (!out.ok) throw new Error(failure(out));
  return JSON.parse(out.stdout) as T;
}

class AppState {
  state = $state<StateReport | undefined>(undefined);
  loadError = $state<string | undefined>(undefined);
  /** Repeated questions that got no answer last time, by what they are for. */
  problems = $state<Partial<Record<Repeated, string>>>({});
  logins = $state<Record<string, Login>>({});
  checkingLogins = $state(false);
  /** Accounts whose limits are being checked right now. */
  checkingLimits = $state<Record<string, true>>({});
  private limitsCheckedAt = 0;
  private view: View = "main";
  usage = $state<Record<string, UsageSummary>>({});
  reportDays = $state(14);
  /** The last 14 days for every account, whatever range the Usage page shows (Overview uses it). */
  usage14 = $state<Record<string, UsageSummary>>({});
  /** Delegated requests per model per day, all of them (`delegate usage --json`); undefined until read. */
  delegateRows = $state<DelegateUsageRow[] | undefined>(undefined);
  /** The tab chosen on each page, kept while the app runs. */
  tabs = $state<Record<string, string>>({});
  scanning = $state(false);
  health = $state<HealthCheck[]>([]);
  checkingHealth = $state(false);
  banner = $state<Banner | undefined>(undefined);
  now = $state(new Date());
  section = $state<Section>("overview");
  focusedProfileId = $state<string | undefined>(undefined);
  dismissedFinding = $state<string | undefined>(localStorage.getItem("dismissedFinding") ?? undefined);
  appearance = $state<Appearance>((localStorage.getItem("appearance") as Appearance) ?? "system");
  showPercentInTray = $state(localStorage.getItem("showPercentInTray") === "true");
  platform = $state("linux");
  /** This program's path (for the start-at-login entry). */
  exe = $state<string | undefined>(undefined);
  /** Chats being moved, by pid: the target account. */
  moving = $state<Record<number, string>>({});
  /** Stopped chats whose account has had room long enough to continue now, by conversation id. */
  dueChats = $state<Record<string, true>>({});
  /** Moved chats that wait on one of Claude's questions in their terminal (conversation id →
   *  whether Continue should tell them to resume their work once answered). */
  waitingChats = $state<Record<string, { resumesWork: boolean }>>({});
  /** When each chat (by conversation id) was last tried for a move. */
  private lastMoveTry: Record<string, number> = {};

  private timer: ReturnType<typeof setInterval> | undefined;
  private ticks = 0;
  private bannerSeq = 0;

  // MARK: Derived

  /** One line while something Spillover does by itself is stuck; it goes when that works again. */
  get trouble(): string | undefined {
    if (this.loadError && this.state) return `Reading accounts and chats did not work: ${this.loadError} It is tried again every 30 seconds; until then this shows what was known ${fmt.relative(new Date(this.state.generatedAt), this.now)}.`;
    return Object.values(this.problems)[0];
  }

  /** Asks a repeated question: with a time limit, and a note while it gets no answer. */
  private async ask(what: Repeated, args: string[], within: number): Promise<CliOutput> {
    const out = await cli(args, undefined, within);
    if (out.timedOut) this.problems[what] = `${DOING[what]} did not work: ${failure(out)} It is tried again by itself.`;
    else delete this.problems[what];
    return out;
  }

  get accounts(): Account[] { return this.state?.accounts ?? []; }

  account(id: string | undefined): Account | undefined {
    return id ? this.accounts.find((a) => a.id === id) : undefined;
  }

  get defaultName(): string { return this.accounts.find((a) => a.isDefault)?.name ?? "Default"; }

  /** The account to lead with: the one picked by the user, else the one closest to a limit. */
  get focus(): Account | undefined {
    return this.account(this.focusedProfileId) ?? this.account(this.state?.focusProfileId) ?? this.accounts[0];
  }

  get staleSessions() { return (this.state?.sessions ?? []).filter((s) => s.state === "stale"); }

  get vscodeConnected(): boolean {
    return this.state?.setup.editors.find((e) => e.id === "code")?.status === "connected";
  }

  get linux(): boolean { return this.platform === "linux"; }

  /** Herdr terminals are used: `hc` is found and the person turned it on in Setup. */
  get herdrOn(): boolean { return !!this.state?.setup.herdr?.found && !!this.state?.setup.herdr?.on; }

  /** Orca's chats start through Spillover's claude: turned on in Setup (`spillover orca on`). */
  get orcaOn(): boolean { return !!this.state?.setup.orca?.on; }

  /** Chats stopped by a limit are resumed without a click: on macOS by typing into their editor
   *  panel, elsewhere in their Herdr terminal or through Orca. */
  get resumesAutomatically(): boolean {
    return resumesAutomatically({ ...this.resumeHosts, linux: this.linux });
  }

  private get resumeHosts() {
    return { resumeChats: !!this.state?.policy.resumeChats, herdrOn: this.herdrOn, orcaOn: this.orcaOn };
  }

  /** What `spillover orca status --json` said last (Setup shows it). */
  orcaStatus = $state<OrcaStatus | undefined>(undefined);
  /** An Orca change is running (it stops and starts Orca, which takes a while). */
  orcaBusy = $state(false);

  async loadOrcaStatus() {
    try { this.orcaStatus = await cliJSON<OrcaStatus>(["orca", "status", "--json"]); } catch { this.orcaStatus = undefined; }
  }

  /** Orca agents were working, so the change was refused: Setup asks before forcing it. */
  orcaNeedsForce = $state<{ on: boolean; message: string } | undefined>(undefined);

  /** Turns Spillover's Orca setup on or off. Orca is stopped and started again by the core,
   *  which refuses while Orca agents work unless `force` (asked for after a confirm). */
  async setOrca(on: boolean, force = false) {
    if (this.orcaBusy) return;
    this.orcaBusy = true;
    this.orcaNeedsForce = undefined;
    try {
      const args = ["orca", on ? "on" : "off", "--json"];
      if (force) args.push("--force");
      const result = orcaChangeResult(await cli(args));
      switch (result.kind) {
        case "done":
          this.orcaStatus = result.report;
          this.show("success", result.report.message);
          break;
        case "needsForce":
          this.orcaNeedsForce = { on, message: result.message };
          break;
        case "refused":
        case "failed":
          this.show("error", result.message);
          break;
      }
      await this.refreshState();
      await this.loadOrcaStatus();
    } finally {
      this.orcaBusy = false;
    }
  }

  // MARK: Connections (Setup)

  /** The last check of Herdr and Orca (`spillover connect … --json`). */
  connections = $state<Partial<Record<ConnectionTool, ConnectionReport>>>({});
  /** Why the last check or save of a tool failed, when it did. */
  connectionError = $state<Partial<Record<ConnectionTool, string>>>({});
  connectionBusy = $state<Partial<Record<ConnectionTool, boolean>>>({});
  /** The Herdr terminal being moved into Orca. */
  movingChat = $state<string | undefined>(undefined);
  /** A busy chat the person asked to move: ask before forcing it. */
  moveNeedsForce = $state<{ terminal: string; title: string; message: string } | undefined>(undefined);

  /** Checks a tool (read-only), or saves the changed choices and then checks it. */
  async checkConnection(tool: ConnectionTool, changed?: Record<string, string>) {
    if (this.connectionBusy[tool]) return;
    this.connectionBusy[tool] = true;
    try {
      const result = connectResult(await cli(connectArgs(tool, changed ?? {}, changed === undefined)));
      if (result.kind === "report") {
        this.connections[tool] = result.report;
        this.connectionError[tool] = undefined;
      } else {
        this.connectionError[tool] = result.message;
      }
    } finally {
      this.connectionBusy[tool] = false;
    }
  }

  /** Moves a Herdr chat into Orca; a busy chat is asked about first, then forced. */
  async moveToOrca(terminal: string, title: string, force = false) {
    if (this.movingChat) return;
    this.movingChat = terminal;
    this.moveNeedsForce = undefined;
    try {
      const args = ["connect", "move", terminal, "--json"];
      if (force) args.push("--force");
      const result = moveResult(await cli(args));
      switch (result.kind) {
        case "moved": this.show(result.record.warning ? "info" : "success", result.message); break;
        case "busy": this.moveNeedsForce = { terminal, title, message: result.message }; break;
        default: this.show("error", result.message);
      }
    } finally {
      this.movingChat = undefined;
    }
    await Promise.all([this.checkConnection("herdr"), this.checkConnection("orca"), this.refreshState()]);
  }

  // MARK: Orca bots and Herdr spaces (tabs of Folders & bots)

  folderTabs = $state<Record<ConnectionTool, FolderTabState>>({ orca: newTab(), herdr: newTab() });
  /** Off until the person turns a tab on. */
  folderTabOn = $state<Record<ConnectionTool, boolean>>({
    orca: localStorage.getItem("orcaTabOn") === "true", herdr: localStorage.getItem("herdrTabOn") === "true",
  });

  /** The tab was opened, or Refresh pressed on it. This and nothing else runs an Orca or Herdr
   *  command for it: one that lists when it is on, else one that only asks whether it is set up. */
  async askFolderTab(tool: ConnectionTool) {
    const tab = this.folderTabs[tool];
    const asked = askTab(tab);
    const answer = tabAnswer(tool, await cli(tabArgs(tool, this.folderTabOn[tool])));
    // The menus read a row's folder from the state, which lists a bot's only when asked to.
    if (takeTab(tab, answer, asked) && tabFolders(tab).some((f) => !this.folder(f))) await this.refreshState();
  }

  leaveFolderTab(tool: ConnectionTool) { dropTab(this.folderTabs[tool]); }

  setFolderTab(tool: ConnectionTool, on: boolean) {
    this.folderTabOn[tool] = on;
    localStorage.setItem(`${tool}TabOn`, String(on));
    if (on) return this.askFolderTab(tool);
    dropTab(this.folderTabs[tool]);
  }

  /** Terminals are connected: the launcher is in place and the shell block is in the rc file. */
  get terminalsConnected(): boolean {
    return !!this.state?.setup.launcherInstalled && !!this.state?.setup.shellConnected;
  }

  get anyEditorConnected(): boolean {
    return (this.state?.setup.editors ?? []).some((e) => e.status === "connected");
  }

  /** Something routes Claude by folder. On Linux terminals are the main connection and editors
   *  an optional extra; on macOS the VS Code panel is. */
  get routingConnected(): boolean {
    return this.linux ? this.terminalsConnected || this.anyEditorConnected : this.vscodeConnected;
  }

  /** Editors the person connected here (remembered until they disconnect them). Only these get a
   *  warning when they are not connected; merely being installed is not a choice. */
  chosenEditors = $state<string[]>([]);

  /** The editor to warn about: on Linux one the person chose that is no longer connected;
   *  on macOS VS Code when it is not connected. */
  get editorWarning(): { id: string; name: string } | undefined {
    const editors = this.state?.setup.editors ?? [];
    if (!this.linux) {
      const code = editors.find((e) => e.id === "code");
      return this.state && !this.vscodeConnected ? { id: "code", name: code?.name ?? "VS Code" } : undefined;
    }
    return editors.find((e) => this.chosenEditors.includes(e.id) && e.status !== "connected" && e.status !== "notFound");
  }

  /** An editor found connected counts as chosen; the other window may have changed the list. */
  private syncChosenEditors(s: StateReport) {
    try { this.chosenEditors = JSON.parse(localStorage.getItem("chosenEditors") ?? "[]") as string[]; } catch { /* keep */ }
    for (const e of s.setup.editors) if (e.status === "connected" && !this.chosenEditors.includes(e.id)) this.rememberEditor(e.id, true);
  }

  private rememberEditor(id: string, chosen: boolean) {
    const set = new Set(this.chosenEditors);
    if (chosen) set.add(id); else set.delete(id);
    this.chosenEditors = [...set];
    localStorage.setItem("chosenEditors", JSON.stringify(this.chosenEditors));
  }

  get isFirstRun(): boolean {
    return this.accounts.length <= 1 && !(this.state?.folders ?? []).some((f) => f.assigned) && !this.state?.setup.launcherInstalled;
  }

  folder(path: string) { return this.state?.folders.find((f) => f.path === path); }

  login(id: string): Login | undefined { return this.logins[id]; }

  /** Why an account shows no limits yet. */
  limitsHint(id: string): string {
    const l = this.logins[id];
    if (l?.state === "loggedOut") return "not logged in";
    if (!l || id in this.checkingLimits) return "checking…";
    return "no reading";
  }

  /** The line shown where an account's limits would be. */
  noLimitsText(id: string, name?: string): string {
    if (this.logins[id]?.state === "loggedOut") return name ? `Log in to ${name} to see its limits.` : "Not logged in.";
    if (id in this.checkingLimits || !this.logins[id]) return "Checking this account's limits…";
    return "No limits reported for this account yet.";
  }

  // MARK: Loading

  start(view: View = "main") {
    this.view = view;
    fmt.home = "";
    void invoke<{ appearance?: Appearance; section?: Section; platform: string; exe?: string }>("launch_options").then((o) => {
      if (o.appearance) this.appearance = o.appearance;
      if (o.section) this.section = o.section;
      this.platform = o.platform;
      this.exe = o.exe;
      // The packaged app starts at login unless someone chose otherwise (asked once).
      if (view === "main" && o.platform === "linux" && o.exe) void cli(["login-start", "default", "--app", o.exe]);
    }).catch(() => {});
    if (view === "main") {
      // A move to Orca cut off by a quit is marked failed, with how to pick the chat up.
      void cli(["connect", "moves", "--json"]);
      // After an update the delegate gateway's service runs the new version (nothing to do otherwise).
      void cli(["delegate", "gateway", "refresh"]);
      this.unlisten.push(listen(LIMITS_STALE_EVENT, () => this.refreshLimitsIfStale()));
    } else {
      this.unlisten.push(listen<string[]>(LIMITS_EVENT, (e) => {
        this.checkingLimits = Object.fromEntries(e.payload.map((id) => [id, true as const]));
      }));
      this.unlisten.push(listen<Shared>(SHARE_EVENT, (e) => this.takeShared(e.payload)));
    }
    if (view === "main") void this.refreshAll();
    // A panel that is opened by the start itself has nothing to show yet.
    else void onScreen("popover").then((open) => { if (open) return this.panelOpened(); });
    this.timer = setInterval(() => this.tick(), 30_000);
  }

  /** Every 30 seconds, also while no window is open: moving and resuming chats depends on it. Only
   *  the main window asks; it passes what it learns on to the panel while that is open. */
  tick() {
    this.now = new Date();
    if (this.view !== "main") return void this.askIfForgotten();
    this.ticks += 1;
    void this.passOnIfOpen();
    void this.checkRun.join();
    if (this.ticks % 10 === 0) void this.refreshLogins();
    void this.scanUsageIfShown();
    if (this.ticks % LIMITS_EVERY_TICKS === 0) {
      void this.stateRun.join();
      // The background refresher or a command may have just checked: not twice.
      if (!refreshedElsewhere(this.state?.setup?.limitsRefresh, Date.now())) void this.refreshLimits();
    } else {
      void this.followRun.join().then(() => this.stateRun.join());
    }
  }

  /** The panel is being shown (both windows hear it): it starts from what the main window knows,
   *  at most one tick old, and gets the answer to a new question right after. */
  async panelOpened() {
    this.now = new Date();
    if (this.view !== "main") {
      // The main window normally answers at once; without its answer the panel asks itself.
      await new Promise((r) => setTimeout(r, 1500));
      return this.askIfForgotten();
    }
    this.passOn();
    this.refreshLimitsIfStale();
    await Promise.all([this.refreshState(), this.checkStoppedChats()]);
  }

  /** When the panel last heard from the main window (`performance.now()`). */
  private heardAt = 0;

  /** The panel, when the main window has not been heard for a while (its page is gone). A closed
   *  panel asks nothing. */
  private async askIfForgotten() {
    if (this.state && performance.now() - this.heardAt < PANEL_ASKS_AFTER_MS) return;
    if (!(await onScreen("popover"))) return;
    await Promise.all([this.stateRun.join(), this.checkRun.join()]);
  }

  /** The main window is being shown. */
  async mainOpened() {
    if (this.view !== "main") return;
    this.now = new Date();
    void this.scanUsageIfShown();
    await this.refreshState();
  }

  private passOn() {
    if (!this.state) return;
    const shared: Shared = {
      state: this.state, askedAgo: performance.now() - this.askedAt, loadError: this.loadError, problems: this.problems,
      logins: this.logins, dueChats: this.dueChats,
    };
    void emit(SHARE_EVENT, $state.snapshot(shared)).catch(() => {});
  }

  private async passOnIfOpen() {
    if (this.view === "main" && (await onScreen("popover"))) this.passOn();
  }

  /** The panel asks for itself after a change made in it; an answer from before that is not taken. */
  private takeShared(s: Shared) {
    this.heardAt = performance.now();
    this.logins = s.logins;
    this.dueChats = s.dueChats;
    this.problems = s.problems;
    const askedAt = performance.now() - s.askedAgo;
    if (this.state && askedAt < this.askedAt) return;
    this.takeState(s.state, askedAt);
    this.loadError = s.loadError;
  }

  private unlisten: Promise<() => void>[] = [];

  stop() {
    if (this.timer) clearInterval(this.timer);
    for (const u of this.unlisten) void u.then((f) => f());
    this.unlisten = [];
  }

  async refreshAll() {
    await this.refreshState();
    void this.checkStoppedChats();
    void this.refreshLogins();
    void this.scanUsageIfShown();
    if (this.view === "main" && !refreshedElsewhere(this.state?.setup?.limitsRefresh, Date.now())) void this.refreshLimits();
  }

  /** Asks Claude for every logged-in account's limits, one account at a time, in the
   *  background (each takes a few seconds). No message is sent; the program records the
   *  reading and the next state load shows it. */
  async refreshLimits() {
    if (this.view !== "main" || Object.keys(this.checkingLimits).length) return;
    const targets = this.accounts.filter((a) => this.logins[a.id]?.state !== "loggedOut").map((a) => a.id);
    if (!targets.length) return;
    this.limitsCheckedAt = Date.now();
    this.checkingLimits = Object.fromEntries(targets.map((id) => [id, true as const]));
    void this.announceLimits();
    let stuck: string | undefined;
    for (const id of targets) {
      await this.ask("limits", ["usage", "--refresh", "--profile", id, "--by", "app", "--json"], ANSWER_WITHIN.round);
      // One account's answer does not make up for another's that never came.
      stuck ??= this.problems.limits;
      if (stuck) this.problems.limits = stuck;
      delete this.checkingLimits[id];
      void this.announceLimits();
      await this.refreshState();
    }
  }

  /** For the menu opening: checks again when the last check is more than a minute old. */
  refreshLimitsIfStale() {
    if (this.view !== "main") { void emit(LIMITS_STALE_EVENT).catch(() => {}); return; }
    if (Date.now() - this.limitsCheckedAt < 60_000) return;
    void this.refreshLimits();
  }

  /** Between checks: records limits Claude saved by itself (a chat, the editor's usage panel). */
  private followRun = single(async () => {
    if (Object.keys(this.checkingLimits).length) return;
    await this.ask("saved", ["usage", "--follow", "--json"], ANSWER_WITHIN.round);
  });

  private announceLimits() {
    return emit(LIMITS_EVENT, Object.keys(this.checkingLimits)).catch(() => {});
  }

  /** Asks for the state. After a change this never settles for an answer from before it. */
  refreshState(): Promise<void> { return this.stateRun.fresh(); }

  /** When the state shown was asked for (`performance.now()`). */
  private askedAt = 0;

  private stateRun = single(async () => {
    const askedAt = performance.now();
    try {
      const rows = (["orca", "herdr"] as const).filter((t) => this.folderTabOn[t]).flatMap((t) => tabFolders(this.folderTabs[t]));
      const s = await cliJSON<StateReport>(["state", "--json", ...new Set(rows)], ANSWER_WITHIN.round);
      this.takeState(s, askedAt);
      this.autoMoveChats();
      this.notifyLoginChanges(s);
    } catch (e) {
      this.loadError = (e as Error).message;
    }
    await this.passOnIfOpen();
  });

  private takeState(s: StateReport, askedAt: number) {
    this.askedAt = askedAt;
    fmt.home = s.home;
    this.state = s;
    this.syncChosenEditors(s);
    this.now = new Date();
    this.loadError = undefined;
    for (const pid of Object.keys(this.moving).map(Number)) {
      const sess = s.sessions.find((x) => x.pid === pid);
      if (!sess || sess.state !== "stale") delete this.moving[pid];
    }
    // A waiting chat that no longer runs has nothing left to continue.
    for (const id of Object.keys(this.waitingChats)) {
      if (!s.sessions.some((x) => x.conversationId === id)) delete this.waitingChats[id];
    }
    this.updateTray();
  }

  /** Login changes already told as a desktop notification (once each, per run of the app). */
  private toldLoginChanges = new Set<string>();

  private notifyLoginChanges(s: StateReport) {
    for (const c of s.loginChanges ?? []) {
      const key = `${c.profileId}|${c.to}|${c.at}`;
      if (this.toldLoginChanges.has(key)) continue;
      this.toldLoginChanges.add(key);
      const name = this.account(c.profileId)?.name ?? c.profileId;
      void invoke("notify", {
        title: `${name} is on another Claude login`,
        body: `It changed from ${c.from} to ${c.to}. If that is wrong, log it in again in Spillover's Accounts.`,
      }).catch(() => {});
    }
  }

  loginChange(id: string) {
    return this.state?.loginChanges?.find((c) => c.profileId === id);
  }

  /** Spillover's MCP logins: `spillover mcp <args>`, then the state again. */
  async mcp(args: string[], done?: string, stdin?: string) {
    const out = await cli(["mcp", ...args], stdin);
    if (!out.ok) return this.show("error", failure(out));
    if (done) this.show("success", done);
    await this.refreshState();
  }

  /** Delegates: `spillover delegate <args>`, then the state again. Returns what it printed, or nothing when it failed. */
  async delegate(args: string[], done?: string, stdin?: string): Promise<string | undefined> {
    const out = await cli(["delegate", ...args], stdin);
    if (!out.ok) {
      this.show("error", failure(out));
      return undefined;
    }
    if (done) this.show("success", done);
    await this.refreshState();
    return out.stdout;
  }

  /** Signs an MCP server in, once for every account, in a terminal window. */
  async mcpLogin(name: string) {
    try {
      await invoke("open_terminal", { args: ["mcp", "login", name] });
    } catch (e) {
      this.show("error", String(e));
    }
  }

  /** The user says the account's new login is right. */
  async confirmLogin(id: string) {
    try {
      const out = await cli(["profile", "login-ok", id]);
      if (!out.ok) throw new Error(failure(out));
      await this.refreshState();
    } catch (e) {
      this.show("error", (e as Error).message);
    }
  }

  async refreshLogins() {
    if (this.checkingLogins) return;
    this.checkingLogins = true;
    try {
      const rows = parsed<Login[]>(await this.ask("logins", ["profile", "logins", "--json"], ANSWER_WITHIN.logins));
      const before = this.logins;
      this.logins = Object.fromEntries(rows.map((r) => [r.profileId, r]));
      // A login that changed (logged in, out, or to another login): check its limits again.
      const changed = rows.some((r) => before[r.profileId] && (before[r.profileId].state !== r.state || before[r.profileId].email !== r.email));
      if (changed) { this.limitsCheckedAt = 0; void this.refreshLimits(); }
      void this.passOnIfOpen();
    } catch {
      // Leave the last known logins.
    } finally {
      this.checkingLogins = false;
    }
  }

  /** When token totals were last asked for. */
  private usageAt = 0;

  /** Only the open window shows token totals: hidden, nobody needs them. */
  private async scanUsageIfShown() {
    if (this.view !== "main" || Math.abs(Date.now() - this.usageAt) < USAGE_EVERY_MS || !(await onScreen("main"))) return;
    await this.usageRun.join();
  }

  scanUsage(): Promise<void> { return this.usageRun.fresh(); }

  private usageRun = single(async () => {
    this.usageAt = Date.now();
    this.scanning = true;
    void this.loadDelegateUsage();
    try {
      const days = this.reportDays;
      const count = async (n: number) => parsed<UsageSummary[]>(await this.ask("usage", ["usage", "--json", "--days", String(n)], ANSWER_WITHIN.usage));
      const rows = await count(days);
      this.usage = Object.fromEntries(rows.map((r) => [r.profileId, r]));
      const rows14 = days === 14 ? rows : await count(14);
      this.usage14 = Object.fromEntries(rows14.map((r) => [r.profileId, r]));
    } catch (e) {
      if (!this.problems.usage) this.show("error", (e as Error).message);
    } finally {
      this.scanning = false;
    }
  });

  /** Every delegated request summed per model and day. All of it is read (not only a range), so
   *  each model keeps its colour, which follows its all-time tokens. */
  async loadDelegateUsage() {
    // Opened right after a start: which providers there are is only known with the first state.
    if (!this.state) await this.stateRun.join();
    if (!this.state?.delegate?.providers.length) return;
    try {
      this.delegateRows = await cliJSON<DelegateUsageRow[]>(["delegate", "usage", "--json"], ANSWER_WITHIN.round);
    } catch {
      // Leave the last rows.
    }
  }

  async gatewayStatus(): Promise<DelegateGatewayStatus | undefined> {
    try { return await cliJSON<DelegateGatewayStatus>(["delegate", "gateway", "status", "--json"]); } catch { return undefined; }
  }

  /** The gateway's log, last `lines` lines. */
  async gatewayLog(lines = 40): Promise<string> {
    const out = await cli(["delegate", "gateway", "logs", String(lines)]);
    return out.ok ? out.stdout : failure(out);
  }

  tab(page: string, fallback: string): string { return this.tabs[page] ?? fallback; }

  async runHealthChecks() {
    this.checkingHealth = true;
    try {
      this.health = await cliJSON<HealthCheck[]>(["doctor", "--json"]);
    } catch (e) {
      this.show("error", (e as Error).message);
    } finally {
      this.checkingHealth = false;
    }
  }

  async which(folder: string): Promise<Resolution | undefined> {
    try { return await cliJSON<Resolution>(["route", "which", folder, "--json"]); } catch { return undefined; }
  }

  async sharing(id: string): Promise<SharingItem[]> {
    try { return await cliJSON<SharingItem[]>(["profile", "sharing", id, "--json"]); } catch { return []; }
  }

  // MARK: Banner

  show(kind: Banner["kind"], text: string) {
    const id = ++this.bannerSeq;
    this.banner = { id, kind, text };
    setTimeout(() => { if (this.banner?.id === id) this.banner = undefined; }, kind === "error" ? 10_000 : 6_000);
  }

  /** Runs a change; shows its error, or `success` when it worked; then reloads. */
  private async change(args: string[], success?: string | ((out: CliOutput) => string), kind: Banner["kind"] = "success"): Promise<boolean> {
    const out = await cli(args);
    if (!out.ok) {
      this.show("error", failure(out));
    } else if (success) {
      this.show(kind, typeof success === "function" ? success(out) : success);
    }
    await this.refreshState();
    return out.ok;
  }

  // MARK: Accounts

  async createProfile(name: string, shares: string[], logInNow: boolean) {
    const out = await cli(["profile", "create", name, "--json"]);
    if (!out.ok) return this.show("error", failure(out));
    const created = JSON.parse(out.stdout) as { id: string; name: string };
    const skipped: string[] = [];
    for (const item of shares) {
      const r = await cli(["profile", "share", created.id, item]);
      if (!r.ok) skipped.push(item);
    }
    // Tracking already chosen for the other accounts carries over to the new one.
    if (this.accounts.some((a) => a.statusline)) await cli(["install", "--statusline", "--profile", created.id]);
    await this.refreshState();
    this.logins[created.id] = { profileId: created.id, state: "loggedOut" };
    this.show("success", `Created “${created.name}”.` + (skipped.length ? ` Not shared (missing in ${this.defaultName}): ${skipped.join(", ")}.` : ""));
    if (logInNow) await this.logIn(created.id);
  }

  async adoptProfile(name: string, dir: string) {
    if (await this.change(["profile", "adopt", name, dir], `Added “${name}” using its existing login.`)) void this.refreshLogins();
  }

  rename(id: string, name: string) { return this.change(["profile", "rename", id, name]); }

  async remove(a: Account, deleteDir: boolean) {
    const args = ["profile", "remove", a.id, "--unassign"];
    if (deleteDir) args.push("--delete-dir");
    await this.change(args, `Removed “${a.name}”. Its folders now use ${this.defaultName}.`, "info");
  }

  /** Opens a terminal running the official Claude login inside the account. */
  async logIn(id: string) {
    const a = this.account(id);
    try {
      await invoke("open_terminal", { args: ["profile", "login", id] });
    } catch (e) {
      return this.show("error", String(e));
    }
    this.show("info", `Terminal opened. Log in with the account for “${a?.name ?? id}”. This updates by itself when you are done.`);
    for (let i = 0; i < 36; i++) {
      await new Promise((r) => setTimeout(r, 5000));
      try {
        const [row] = await cliJSON<Login[]>(["profile", "logins", id, "--json"]);
        if (row?.state === "loggedIn") {
          this.logins[id] = row;
          void this.refreshLimits();
          this.show("success", `“${a?.name ?? id}” is logged in as ${row.email ?? "your account"}.`);
          return;
        }
      } catch { /* keep waiting */ }
    }
  }

  async logOut(id: string) {
    const out = await cli(["profile", "logout", id]);
    if (!out.ok) this.show("error", `Log out failed: ${failure(out)}`);
    await this.refreshLogins();
  }

  async openShell(id: string, folder?: string) {
    try {
      await invoke("open_account_shell", { id, folder });
    } catch (e) {
      this.show("error", String(e));
    }
  }

  async share(item: string, id: string, enabled: boolean) {
    const out = await cli(enabled ? ["profile", "share", id, item, "--replace"] : ["profile", "unshare", id, item]);
    if (!out.ok) this.show("error", failure(out));
  }

  /** Organization accounts: whether Auto may move chats (with their history) there. */
  setOrganizationMoves(id: string, allowed: boolean) {
    return this.change(["policy", "org-moves", id, allowed ? "on" : "off"]);
  }

  setCap(id: string, which: "week" | "session", value: number | undefined) {
    return this.change(["policy", "cap", id, which, value === undefined ? "none" : String(value)]);
  }

  // MARK: Folders

  async assign(folder: string, profileId: string) {
    const name = profileId === "auto" ? "Auto" : (this.account(profileId)?.name ?? profileId);
    await this.change(["route", "set", folder, profileId], `${fmt.folderName(folder)} → ${name}. New Claude chats there use it.`);
  }

  /** Gives a folder another account. Open chats there keep their account until restarted. */
  async switchWindow(folder: string, profileId: string) {
    await this.assign(folder, profileId);
    this.moveStale(folder);
  }

  private moveStale(folder: string) {
    const stale = this.staleSessions.filter((s) => s.cwd && (s.cwd === folder || s.cwd.startsWith(folder + "/")));
    for (const s of stale) this.restartOnAssignedAccount(s.pid);
  }

  /** Puts a folder on Auto with every account (`all`) or only some. Limited, its open chats on
   *  other accounts move like any automatic move: when idle, once a chosen account has room. */
  async setAuto(folder: string, accounts: "all" | string[], moveOpen = true) {
    const names = accounts === "all" ? "Auto" : `Auto, only ${accounts.map((id) => this.account(id)?.name ?? id).join(", ")}`;
    await this.change(autoArgs(folder, accounts), `${fmt.folderName(folder)} → ${names}. New Claude chats there use it.`);
    if (accounts === "all" && moveOpen) this.moveStale(folder);
  }

  unassign(folder: string) { return this.change(["route", "unset", folder]); }

  /** What a folder's chats run on; `id` undefined follows the folders above again. `accepted`: the
   *  person said yes to sending them to other providers. */
  setFolderModel(folder: string, id: string | undefined, accepted = false) {
    return this.change(folderModelArgs(folder, id, accepted), `${fmt.folderName(folder)}: new chats there and in the folders below it follow this. Open chats keep their model until they restart.`);
  }

  /** Which of your Claude accounts a tier folder's chats may start on. */
  setFolderAccounts(folder: string, accounts: TierAccounts) {
    return this.change(folderAccountsArgs(folder, accounts), accounts === "any"
      ? `${fmt.folderName(folder)}: chats may start on any switched-on account. A chat's history stays on the account that ran it.`
      : `${fmt.folderName(folder)}: new chats follow this.`);
  }

  /** The tool servers a folder's chats would get, and which are left out. */
  async folderServers(folder: string): Promise<FolderServersAnswer | undefined> {
    try { return await cliJSON<FolderServersAnswer>(["folder", "servers", folder, "--json"]); } catch { return undefined; }
  }

  /** Chats in the folder start without these; undefined follows the folders above again. */
  leaveOutServers(folder: string, names: string[] | undefined) {
    return this.change(leaveOutArgs(folder, names), `${fmt.folderName(folder)}: new chats follow this. ${OPEN_CHATS}`);
  }

  /** What any folder's chats run on (for a folder the state does not list). */
  async runsOn(folder: string): Promise<RunsOn | undefined> {
    try { return await cliJSON<RunsOn>(["folder", "model", folder, "--json"]); } catch { return undefined; }
  }

  setUnassigned(target: string | undefined) {
    return this.change(["policy", "unassigned", target ?? "default"]);
  }

  /** A chat still on its old account: moved once its current reply ends (the core decides
   *  whether it can be, and says why not). */
  async restartOnAssignedAccount(pid: number, automatic = false, confirmed = false): Promise<void> {
    const s = this.state?.sessions.find((x) => x.pid === pid);
    if (!s || pid in this.moving) return;
    this.moving[pid] = s.expected ?? "";
    const args = ["chats", "move", String(pid), "--json"];
    if (automatic) args.push("--auto");
    if (confirmed) args.push("--confirmed");
    const out = await cli(args);
    delete this.moving[pid];
    if (out.ok && !automatic && !confirmed) {
      const report = JSON.parse(out.stdout) as MoveReport;
      if (report.outcome === "needsConfirmation") {
        // An organization account: its admins may be able to read the moved chat.
        const yes = await ask(report.message ?? "This account belongs to an organization. Move this chat anyway?", {
          title: "Move to an organization account?", kind: "warning", okLabel: "Move", cancelLabel: "Cancel",
        });
        if (yes) return this.restartOnAssignedAccount(pid, false, true);
        return;
      }
    }
    if (s.conversationId) this.lastMoveTry[s.conversationId] = Date.now();
    if (!out.ok) {
      if (!automatic) this.show("error", failure(out));
    } else {
      const report = JSON.parse(out.stdout) as MoveReport;
      if (report.notice && report.message) this.show(report.notice, report.message);
      if (report.outcome === "needsYou" && report.conversationId) {
        this.waitingChats[report.conversationId] = { resumesWork: report.continueResumesWork ?? false };
      }
    }
    await this.refreshState();
  }

  /** A moved chat whose question the person answered: tells it to resume its work (the core
   *  types nothing while Claude still waits). */
  async continueWaiting(conversationId: string) {
    const waiting = this.waitingChats[conversationId];
    const args = ["chats", "continue", conversationId, "--json"];
    if (waiting?.resumesWork) args.splice(3, 0, "--moved");
    const out = await cli(args);
    if (!out.ok) return this.show("error", failure(out));
    const report = JSON.parse(out.stdout) as ResumeReport;
    if (report.outcome !== "needsYou") delete this.waitingChats[conversationId];
    if (report.message) this.show(report.outcome === "resumed" ? "success" : report.outcome === "needsYou" ? "info" : "error", report.message);
    await this.refreshState();
  }

  /** Notes since when each stopped chat's account has room (the core keeps that in its resume
   *  log) and which chats can continue now. */
  checkStoppedChats(): Promise<void> { return this.checkRun.fresh(); }

  private checkRun = single(async () => {
    const out = await this.ask("chats", ["chats", "check", "--json"], ANSWER_WITHIN.round);
    if (!out.ok) return void this.passOnIfOpen();
    const check = JSON.parse(out.stdout) as ResumeCheck;
    this.dueChats = Object.fromEntries(check.due.map((d) => [d.conversationId, true as const]));
    if (this.view === "main" && resumesDueChats(this.resumeHosts) && check.due.length) {
      // Not waited for: resuming takes a while, and the next check must not wait for it.
      void this.resumeDue(check.due.map((d) => d.conversationId));
    }
    await this.passOnIfOpen();
  });

  private resuming = false;

  /** Due chats that run in Herdr terminals or in Orca are resumed there, one at a time. The
   *  others keep their Continue button. */
  private async resumeDue(ids: string[]) {
    if (this.resuming) return;
    this.resuming = true;
    try {
      for (const id of ids) {
        if (this.beingResumed.has(id)) continue;
        let timer: ReturnType<typeof setTimeout> | undefined;
        const turn = new Promise<"late">((r) => { timer = setTimeout(() => r("late"), RESUME_TURN_MS); });
        if ((await Promise.race([this.resumeOne(id), turn])) === "late") {
          this.problems.resume = `${DOING.resume} is taking unusually long. It is left to finish; the others go on.`;
        }
        clearTimeout(timer);
      }
    } finally {
      this.resuming = false;
    }
    await this.refreshState();
  }

  /** Chats whose `chats resume` has not ended: never asked for a second time meanwhile. */
  private beingResumed = new Set<string>();

  private async resumeOne(id: string) {
    this.beingResumed.add(id);
    try {
      const out = await cli(["chats", "resume", id, "--json"]);
      if (!out.ok) return;
      const report = JSON.parse(out.stdout) as ResumeReport;
      if (report.outcome === "resumed") delete this.dueChats[id];
      const tone = report.outcome === "resumed" ? "success" : report.outcome === "needsYou" ? "info" : "error";
      if (report.message) this.show(tone, report.message);
    } finally {
      this.beingResumed.delete(id);
      if (!this.beingResumed.size) delete this.problems.resume;
    }
  }

  /** Gets a due chat onto its account; its next message then continues it there. */
  async prepareResume(conversationId: string) {
    const out = await cli(["chats", "prepare", conversationId, "--json"]);
    if (!out.ok) return this.show("error", failure(out));
    const report = JSON.parse(out.stdout) as PrepareReport;
    this.show(report.outcome === "ready" ? "success" : "error", report.message);
    await this.checkStoppedChats();
    await this.refreshState();
  }

  /** Auto folders: moves open chats off an account that ran low. The core picks which chats
   *  qualify; a chat is not tried again for ten minutes. */
  private autoMoveChats() {
    // Only the main window acts, so the menu's copy never starts the same move twice.
    if (this.view !== "main" || !this.state?.policy.moveOpenChats) return;
    const now = Date.now();
    for (const s of this.staleSessions) {
      const reachable = !!s.editor || (this.herdrOn && !!s.herdrTerminal) || (this.orcaOn && s.orca === "chat");
      if (!reachable || !s.conversationId || s.pid in this.moving) continue;
      if (now - (this.lastMoveTry[s.conversationId] ?? 0) < 10 * 60_000) continue;
      void this.restartOnAssignedAccount(s.pid, true);
    }
  }

  async chooseFolder(title = "Choose a project folder. Everything inside it will use the account you pick."): Promise<string | undefined> {
    const picked = await openDialog({ directory: true, multiple: false, title });
    return typeof picked === "string" ? picked : undefined;
  }

  async openInEditor(folder: string, editor = "code") {
    const out = await cli(["open", folder, "--editor", editor]);
    if (!out.ok) this.show("error", failure(out));
  }

  async chooseFile(title: string, extensions: string[]): Promise<string | undefined> {
    const picked = await openDialog({ directory: false, multiple: false, title, filters: [{ name: "Files", extensions }] });
    return typeof picked === "string" ? picked : undefined;
  }

  /** Makes images or a video (`spillover delegate image|video --json`). Throws with the CLI's message. */
  async generate(kind: MediaKind, prompt: string, output: string): Promise<MediaResult> {
    const out = await cli(["delegate", kind, "-o", output, "--json", "--", prompt]);
    await this.refreshState();
    if (!out.ok) throw new Error(failure(out));
    return JSON.parse(out.stdout) as MediaResult;
  }

  /** A generated image as a data URL, for its thumbnail. */
  async imagePreview(path: string): Promise<string | undefined> {
    try { return (await invoke<string | null>("image_preview", { path })) ?? undefined; } catch { return undefined; }
  }

  async openFile(path: string) {
    try { await invoke("open_file", { path }); } catch (e) { this.show("error", String(e)); }
  }

  async reveal(path: string) {
    try { await invoke("reveal", { path }); } catch (e) { this.show("error", String(e)); }
  }

  // MARK: Setup

  async connect(editor: string, name: string, force = false) {
    const args = ["install", "--editor", editor];
    if (force) args.push("--force");
    this.rememberEditor(editor, true);
    return this.change(args, `${name} connected. Reload its windows (or start new Claude chats) to apply.`);
  }

  disconnect(editor: string, name: string) {
    this.rememberEditor(editor, false);
    return this.change(["uninstall", "--editor", editor], `${name} disconnected and restored.`, "info");
  }

  setShell(on: boolean) {
    return on
      ? this.change(["install", "--shell"], "Terminals connected. Open a new terminal window to apply.")
      : this.change(["uninstall", "--shell"]);
  }

  setHerdr(on: boolean) {
    return this.change(["policy", "herdr", on ? "on" : "off"]);
  }

  setStatusline(id: string, on: boolean) {
    return this.change(on ? ["install", "--statusline", "--profile", id] : ["uninstall", "--statusline", "--profile", id]);
  }

  setUsageTimer(on: boolean) {
    return on
      ? this.change(["install", "--usage-timer"], "Limits now refresh in the background whenever this app has not checked them.")
      : this.change(["uninstall", "--usage-timer"]);
  }

  setStartAtLogin(on: boolean) {
    if (!this.exe) return Promise.resolve(false);
    return on
      ? this.change(["login-start", "on", "--app", this.exe], "Spillover will start in the tray when you log in.")
      : this.change(["login-start", "off"]);
  }

  uninstallEverything() {
    for (const id of this.chosenEditors) this.rememberEditor(id, false);
    return this.change(["uninstall"], "Everything Spillover changed has been undone. Accounts and folders are kept.", "info");
  }

  setPolicy(...args: string[]) { return this.change(["policy", ...args]); }

  // MARK: Preferences

  setAppearance(a: Appearance) {
    this.appearance = a;
    localStorage.setItem("appearance", a);
  }

  setShowPercentInTray(on: boolean) {
    this.showPercentInTray = on;
    localStorage.setItem("showPercentInTray", String(on));
    this.updateTray();
  }

  dismissFinding(key: string) {
    this.dismissedFinding = key;
    localStorage.setItem("dismissedFinding", key);
  }

  private updateTray() {
    const peak = Math.max(-1, ...this.accounts.map((a) => a.usage?.peak ?? -1));
    const title = this.showPercentInTray && peak >= 0 ? fmt.percent(peak) : null;
    void invoke("set_tray_title", { title }).catch(() => {});
  }
}

export const app = new AppState();
