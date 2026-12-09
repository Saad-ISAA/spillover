// What the windows show, loaded from the `spillover` program, and the actions their buttons take.
// Mirrors the macOS app's AppModel, but every read and every change goes through the program:
// no file is read and no decision is made here.

import { invoke } from "@tauri-apps/api/core";
import { open as openDialog } from "@tauri-apps/plugin-dialog";
import { fmt } from "./fmt";
import type {
  Account, HealthCheck, Login, MoveReport, PrepareReport, Resolution, ResumeCheck, Section, SharingItem, StateReport, UsageSummary,
} from "./types";

interface CliOutput { ok: boolean; code: number; stdout: string; stderr: string }

export interface Banner { id: number; kind: "info" | "success" | "error"; text: string }

export type Appearance = "system" | "light" | "dark";

async function cli(args: string[]): Promise<CliOutput> {
  try {
    return await invoke<CliOutput>("run_cli", { args });
  } catch (e) {
    return { ok: false, code: -1, stdout: "", stderr: String(e) };
  }
}

function failure(out: CliOutput): string {
  const text = (out.stderr || out.stdout).trim().replace(/^error:\s*/, "");
  return text || `spillover exited with ${out.code}`;
}

async function cliJSON<T>(args: string[]): Promise<T> {
  const out = await cli(args);
  if (!out.ok) throw new Error(failure(out));
  return JSON.parse(out.stdout) as T;
}

class AppState {
  state = $state<StateReport | undefined>(undefined);
  loadError = $state<string | undefined>(undefined);
  logins = $state<Record<string, Login>>({});
  checkingLogins = $state(false);
  usage = $state<Record<string, UsageSummary>>({});
  reportDays = $state(14);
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
  /** Chats being moved, by pid: the target account. */
  moving = $state<Record<number, string>>({});
  /** Stopped chats whose account has had room long enough to continue now, by conversation id. */
  dueChats = $state<Record<string, true>>({});
  /** When each chat (by conversation id) was last tried for a move. */
  private lastMoveTry: Record<string, number> = {};

  private timer: ReturnType<typeof setInterval> | undefined;
  private ticks = 0;
  private bannerSeq = 0;

  // MARK: Derived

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

  get isFirstRun(): boolean {
    return this.accounts.length <= 1 && !(this.state?.folders ?? []).some((f) => f.assigned) && !this.state?.setup.launcherInstalled;
  }

  folder(path: string) { return this.state?.folders.find((f) => f.path === path); }

  login(id: string): Login | undefined { return this.logins[id]; }

  /** Why an account shows no limits yet. */
  limitsHint(id: string): string {
    const l = this.logins[id];
    if (l?.state === "loggedOut") return "not logged in";
    if (!l) return "checking…";
    return "no reading";
  }

  // MARK: Loading

  start() {
    fmt.home = "";
    void invoke<{ appearance?: Appearance; section?: Section; platform: string }>("launch_options").then((o) => {
      if (o.appearance) this.appearance = o.appearance;
      if (o.section) this.section = o.section;
      this.platform = o.platform;
    }).catch(() => {});
    void this.refreshAll();
    this.timer = setInterval(() => {
      this.now = new Date();
      this.ticks += 1;
      void this.refreshState();
      void this.checkStoppedChats();
      if (this.ticks % 10 === 0) void this.refreshLogins();
      if (this.ticks % 20 === 0 && !this.scanning) void this.scanUsage();
    }, 30_000);
  }

  stop() { if (this.timer) clearInterval(this.timer); }

  async refreshAll() {
    await this.refreshState();
    void this.checkStoppedChats();
    void this.refreshLogins();
    void this.scanUsage();
  }

  async refreshState() {
    try {
      const s = await cliJSON<StateReport>(["state", "--json"]);
      fmt.home = s.home;
      this.state = s;
      this.now = new Date();
      this.loadError = undefined;
      for (const pid of Object.keys(this.moving).map(Number)) {
        const sess = s.sessions.find((x) => x.pid === pid);
        if (!sess || sess.state !== "stale") delete this.moving[pid];
      }
      this.updateTray();
      this.autoMoveChats();
    } catch (e) {
      this.loadError = (e as Error).message;
    }
  }

  async refreshLogins() {
    if (this.checkingLogins) return;
    this.checkingLogins = true;
    try {
      const rows = await cliJSON<Login[]>(["profile", "logins", "--json"]);
      this.logins = Object.fromEntries(rows.map((r) => [r.profileId, r]));
    } catch {
      // Leave the last known logins.
    } finally {
      this.checkingLogins = false;
    }
  }

  async scanUsage() {
    this.scanning = true;
    try {
      const rows = await cliJSON<UsageSummary[]>(["usage", "--json", "--days", String(this.reportDays)]);
      this.usage = Object.fromEntries(rows.map((r) => [r.profileId, r]));
    } catch (e) {
      this.show("error", (e as Error).message);
    } finally {
      this.scanning = false;
    }
  }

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
    const stale = this.staleSessions.filter((s) => s.cwd && (s.cwd === folder || s.cwd.startsWith(folder + "/")));
    for (const s of stale) this.restartOnAssignedAccount(s.pid);
  }

  unassign(folder: string) { return this.change(["route", "unset", folder]); }

  setUnassigned(target: string | undefined) {
    return this.change(["policy", "unassigned", target ?? "default"]);
  }

  /** A chat still on its old account: moved once its current reply ends (the core decides
   *  whether it can be, and says why not). */
  async restartOnAssignedAccount(pid: number, automatic = false) {
    const s = this.state?.sessions.find((x) => x.pid === pid);
    if (!s || pid in this.moving) return;
    this.moving[pid] = s.expected ?? "";
    const args = ["chats", "move", String(pid), "--json"];
    if (automatic) args.push("--auto");
    const out = await cli(args);
    delete this.moving[pid];
    if (s.conversationId) this.lastMoveTry[s.conversationId] = Date.now();
    if (!out.ok) {
      if (!automatic) this.show("error", failure(out));
    } else {
      const report = JSON.parse(out.stdout) as MoveReport;
      if (report.notice && report.message) this.show(report.notice, report.message);
    }
    await this.refreshState();
  }

  /** Notes since when each stopped chat's account has room (the core keeps that in its resume
   *  log) and which chats can continue now. */
  async checkStoppedChats() {
    const out = await cli(["chats", "check", "--json"]);
    if (!out.ok) return;
    const check = JSON.parse(out.stdout) as ResumeCheck;
    this.dueChats = Object.fromEntries(check.due.map((d) => [d.conversationId, true as const]));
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
    if (!this.state?.policy.moveOpenChats) return;
    const now = Date.now();
    for (const s of this.staleSessions) {
      if (!s.editor || !s.conversationId || s.pid in this.moving) continue;
      if (now - (this.lastMoveTry[s.conversationId] ?? 0) < 10 * 60_000) continue;
      void this.restartOnAssignedAccount(s.pid, true);
    }
  }

  async chooseFolder(): Promise<string | undefined> {
    const picked = await openDialog({
      directory: true, multiple: false,
      title: "Choose a project folder. Everything inside it will use the account you pick.",
    });
    return typeof picked === "string" ? picked : undefined;
  }

  async openInEditor(folder: string, editor = "code") {
    const out = await cli(["open", folder, "--editor", editor]);
    if (!out.ok) this.show("error", failure(out));
  }

  async reveal(path: string) {
    try { await invoke("reveal", { path }); } catch (e) { this.show("error", String(e)); }
  }

  // MARK: Setup

  connect(editor: string, name: string, force = false) {
    const args = ["install", "--editor", editor];
    if (force) args.push("--force");
    return this.change(args, `${name} connected. Reload its windows (or start new Claude chats) to apply.`);
  }

  disconnect(editor: string, name: string) {
    return this.change(["uninstall", "--editor", editor], `${name} disconnected and restored.`, "info");
  }

  setShell(on: boolean) {
    return on
      ? this.change(["install", "--shell"], "Terminals connected. Open a new terminal window to apply.")
      : this.change(["uninstall", "--shell"]);
  }

  setStatusline(id: string, on: boolean) {
    return this.change(on ? ["install", "--statusline", "--profile", id] : ["uninstall", "--statusline", "--profile", id]);
  }

  setUsageTimer(on: boolean) {
    return on
      ? this.change(["install", "--usage-timer"], "Limits now refresh every 15 minutes, even while this window is closed.")
      : this.change(["uninstall", "--usage-timer"]);
  }

  uninstallEverything() {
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
