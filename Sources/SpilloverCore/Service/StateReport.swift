import Foundation

/// Everything a Spillover window shows, read from files in one pass and computed by the same
/// code the command line uses: accounts with their limits and forecasts, folder assignments and
/// what each folder resolves to, running sessions, setup state, the Auto policy and chats stopped
/// by a limit. Desktop front ends render this (as `spillover state --json`) and keep no logic of
/// their own. Reading it changes nothing: no file is written and no process is started.
///
/// The contract is documented in docs/state-json.md; bump `schema` when a field changes meaning.
public struct StateReport: Encodable, Sendable {
    public static let schema = 1

    public struct Forecast: Encodable, Sendable {
        public let windowStart: Date
        public let resetsAt: Date
        public let used: Double
        public let elapsedFraction: Double
        public let paceDelta: Double
        /// tooEarly, idle, full, lastsUntilReset or runsOut.
        public let outlook: String
        public let runsOutAt: Date?
        /// Seconds between running out and the reset.
        public let early: Double?
        public let projected: Double?
        /// 0 when calm; 2...3 when heading to the limit early; 3 when full. Orders findings.
        public let urgency: Double

        init(_ f: PaceForecast) {
            windowStart = f.windowStart
            resetsAt = f.resetsAt
            used = f.used
            elapsedFraction = f.elapsedFraction
            paceDelta = f.paceDelta
            switch f.outlook {
            case .tooEarly: (outlook, runsOutAt, early, projected, urgency) = ("tooEarly", nil, nil, nil, 0)
            case .idle: (outlook, runsOutAt, early, projected, urgency) = ("idle", nil, nil, nil, 0)
            case .full: (outlook, runsOutAt, early, projected, urgency) = ("full", nil, nil, nil, 3)
            case .lastsUntilReset(let p): (outlook, runsOutAt, early, projected, urgency) = ("lastsUntilReset", nil, nil, p, 0)
            case .runsOut(let at, let e):
                (outlook, runsOutAt, early, projected) = ("runsOut", at, e, nil)
                urgency = 2 + min(e, 86400 * 7) / (86400 * 7)
            }
        }
    }

    public struct Window: Encodable, Sendable {
        /// five_hour, seven_day or spend_limit.
        public let kind: String
        /// Used now: 0 once the window has reset, whatever the last reading said.
        public let used: Double
        /// As last reported.
        public let reported: Double
        public let resetsAt: Date
        public let forecast: Forecast?
        /// The cap the user set for this window, if any, and whether it is reached.
        public let cap: Double?
        public let capReached: Bool
    }

    public struct Usage: Encodable, Sendable {
        public let capturedAt: Date
        public let model: String?
        /// The fullest window now.
        public let peak: Double
        public let windows: [Window]
        /// Auto treats the account as out of room (over its threshold or forecast to run out soon).
        public let outOfRoom: Bool
    }

    public struct Account: Encodable, Sendable {
        public let id: String
        public let name: String
        public let isDefault: Bool
        public let configDir: String?
        /// Folders assigned to this account directly.
        public let folders: [String]
        /// Nil when no limits were reported, or when the reading belongs to another login.
        public let usage: Usage?
        /// Limit readings over the last days (for the pace and history charts).
        public let history: [UsagePoint]
        /// Limit tracking through the Claude statusline is on for this account.
        public let statusline: Bool
        /// Running Claude sessions on this account.
        public let running: Int
        /// Other accounts holding the same Claude login (they share one set of limits).
        public let sameLoginAs: [String]
        /// Auto skips this account (not logged in).
        public let autoUnavailable: Bool
        /// The login belongs to an organization (Team or Enterprise): moving a chat there needs a
        /// confirmation, and Auto moves chats there only when `autoMovesAllowed`.
        public let organization: Bool
        public let autoMovesAllowed: Bool
    }

    public struct Resolved: Encodable, Sendable {
        /// unrouted, routed or refused.
        public let kind: String
        public let profileId: String?
        /// The assigned folder the account comes from (the folder itself or one above it).
        public let via: String?
        /// The route is Auto's (the account was picked by the Auto policy).
        public let auto: Bool
        /// The route comes from the choice for unassigned folders rather than an assigned folder.
        public let fromUnassignedChoice: Bool
        public let message: String?
        /// The folder is in a git worktree without a route of its own, and `via` is its main
        /// repository's route.
        public var viaMainRepository: Bool = false
    }

    public struct Folder: Encodable, Sendable {
        public let path: String
        /// The account set on exactly this folder (an id, `auto` or `default`), nil when inherited.
        public let exact: String?
        public let resolution: Resolved
        public let assigned: Bool
        public let recent: Bool
        /// Editors whose Claude chats run in this folder or below it now (code, cursor, ...).
        public let openIn: [String]
        /// What the folder's chats run on: the setting, the folder it comes from, the model now.
        public let runsOn: FolderModels.Report
        /// The accounts Auto is limited to here (set on this folder or one above it); nil when Auto
        /// may use every account, or the folder is not on Auto.
        public var autoAccounts: AutoAccounts? = nil
        /// The tool servers its chats start without; nil when nothing is chosen here or above.
        public var leftOutServers: FolderServers.Choice? = nil
    }

    public struct Session: Encodable, Sendable {
        public let pid: Int32
        public let cwd: String?
        public let editor: String?
        public let startedAt: Date?
        public let conversationId: String?
        public let actualProfileId: String?
        /// matches, stale, refusedNow, unknownAccount or background.
        public let state: String
        /// For stale: the account the folder uses now.
        public let expected: String?
        /// The Herdr terminal the chat runs in (`t7`), when it runs in one.
        public let herdrTerminal: String?
        /// The chat runs in Orca: its kind there (chat, or terminal for a claude typed into an
        /// Orca terminal), when Orca started it.
        public var orca: String? = nil
    }

    /// Chats grouped by the folder that decides their account (an editor window, roughly).
    public struct OpenWindow: Encodable, Sendable {
        public let folder: String
        public let pids: [Int32]
    }

    public struct Headroom: Encodable, Sendable {
        public let profileId: String
        public let peak: Double?
    }

    /// The most urgent limit across accounts: used up, or heading there before it resets.
    public struct Finding: Encodable, Sendable {
        public let profileId: String
        public let kind: String
        /// Identifies this finding until its window resets (for dismissing it).
        public let key: String
    }

    public struct EditorState: Encodable, Sendable {
        public let id: String
        public let name: String
        /// connected, notConnected, otherWrapper or notFound.
        public let status: String
        public let otherWrapper: String?
        public let extensionVersion: String?
        /// ok, extensionNotFound, wrapperSettingMissing or wrapperScopeChanged.
        public let contract: String?
    }

    public struct SetupState: Encodable, Sendable {
        public let editors: [EditorState]
        public let launcherInstalled: Bool
        public let shellConnected: Bool
        /// The shell startup files the terminal hook goes into, shortened against home.
        public let shellFiles: [String]
        /// Linux: the systemd user timer that refreshes limits is installed (nil elsewhere).
        public let usageTimer: Bool?
        /// Herdr terminals: whether its `hc` command is found, and whether the person turned
        /// Spillover's use of it on.
        public let herdr: HerdrState
        /// Orca: whether it is installed here, and whether Spillover's setup is on (`spillover
        /// orca on`). Whether it runs is `spillover orca status --json`.
        public var orca: OrcaState = OrcaState(found: false, on: false)
        /// Linux: the desktop app starts at login (nil elsewhere).
        public var startAtLogin: Bool? = nil
        /// When limits were last refreshed on this computer, by what, and accounts whose last
        /// check did not refresh (nil when never).
        public var limitsRefresh: LimitsRefreshState? = nil
    }

    public struct LimitsRefreshState: Encodable, Sendable {
        public let at: Date
        /// app, mac-app, background or command.
        public let by: String
        /// Account id to signed-out, rate-limited, no-reading, no-claude or failed; refreshed
        /// accounts are left out.
        public let problems: [String: String]
    }

    public struct HerdrState: Encodable, Sendable {
        public let found: Bool
        public let on: Bool
    }

    public struct OrcaState: Encodable, Sendable {
        public let found: Bool
        public let on: Bool
    }

    public struct Policy: Encodable, Sendable {
        public let unassigned: String?
        public let threshold: Double
        public let runOutMinutes: Double
        public let moveOpenChats: Bool
        public let resumeChats: Bool
        /// Account ids in the order Auto breaks ties.
        public let order: [String]
        public let unavailable: [String]
    }

    /// An account that started holding another Claude login, waiting for the user to confirm.
    public struct LoginChange: Encodable, Sendable {
        public let profileId: String
        public let from: String
        public let to: String
        public let at: Date
    }

    /// MCP servers signed in once for the whole machine, and ones in the normal setup that could be.
    public struct McpLoginsState: Encodable, Sendable {
        public let servers: [McpLogins.Status]
        public let candidates: [McpLogins.Candidate]
        /// The servers each listed folder's chats get.
        public let folders: [McpLogins.FolderServers]
        /// Servers the normal setup sets for one folder only (Claude's local scope): they never
        /// reach other accounts. Names, folders and kinds only, never their settings.
        public let local: [McpScopes.LocalServer]
    }

    public struct McpServerState: Encodable, Sendable, Equatable {
        /// Every account's chats get the read-only server (`spillover mcp-server install`).
        public let installed: Bool
        /// The bot set to get the act tools (`spillover mcp-server ops-bot`), if any.
        public let opsBot: String?
    }

    public struct StoppedChat: Encodable, Sendable {
        public let conversationId: String
        public let title: String?
        public let cwd: String
        public let stoppedAt: Date
        public let profileId: String
        /// The account it continues on; nil when its folder is refused.
        public let targetProfileId: String?
        /// Why its folder is refused, and what to do about it, when `targetProfileId` is nil.
        public var problem: String? = nil
        public let pausedAtCap: Bool
        /// When it is expected to have room again (plus the grace minute).
        public let expected: Date?
        public let roomSince: Date?
        public let attemptedAt: Date?
        public let outcome: String?
        public let tries: Int?
        public let retrying: Bool
        public let missed: Bool
    }

    public let schema: Int
    public let generatedAt: Date
    /// linux or macos.
    public let platform: String
    public let home: String
    public let accounts: [Account]
    public let routesProblem: String?
    public let loginChanges: [LoginChange]
    public let mcpLogins: McpLoginsState
    /// Spillover's own MCP server: whether chats get the read-only one, and the ops bot.
    public var mcpServer = McpServerState(installed: false, opsBot: nil)
    /// Delegates: providers (never their keys), models, the gateway, the CLAUDE.md switch, usage.
    public let delegate: Delegates.State
    public let folders: [Folder]
    /// Why the folders' models can't be read (every folder then runs Claude as usual).
    public var folderModelsProblem: String? = nil
    /// What a folder can be set to run on; a `warning` is to be accepted first.
    public var folderModelChoices: [FolderModels.Option] = []
    /// Why the tool servers folders leave out can't be read (chats then start with all of them).
    public var folderServersProblem: String? = nil
    public let sessions: [Session]
    public let openWindows: [OpenWindow]
    public let headroom: [Headroom]
    /// The account to lead with when the user has picked none: the one closest to a limit.
    public let focusProfileId: String?
    public let finding: Finding?
    public let lastCapture: Date?
    public let setup: SetupState
    public let policy: Policy
    public let stoppedChats: [StoppedChat]
    /// Recent launch decisions, newest first.
    public let launches: [String]
}

extension StateReport {
    /// Reads the current state. `sessions` replaces the process table (demo homes).
    public static func build(env: SBEnvironment, now: Date = Date(), sessions demo: [RunningSession]? = nil, also: [String] = []) -> StateReport {
        let service = AppService(env: env)
        let profiles = (try? service.allProfiles()) ?? [Profile.builtInDefault()]
        var routesProblem: String?
        let routes: [Route]
        do { routes = try service.routes.routes() } catch {
            routes = []
            routesProblem = error.localizedDescription
        }
        let policy = AutoPolicyStore(env: env).current()

        // A reading taken while an account held another login is not its usage.
        var logins: [String: String?] = [:]
        for p in profiles { logins[p.id] = AccountIdentity.current(p, env: env) }
        let snapshots = service.usageSnapshots().filter { id, s in !s.isFromAnotherLogin(than: logins[id] ?? nil) }
        let history = service.usageHistory()

        let scanner = SessionScanner(env: env)
        let assessed = scanner.assess(demo ?? scanner.scan())
        let statusline = StatuslineInstaller(env: env)

        let plans = AccountPlans(env: env)
        let accounts = profiles.map { p -> Account in
            let login = logins[p.id] ?? nil
            let twins = login == nil ? [] : profiles.filter { $0.id != p.id && (logins[$0.id] ?? nil) == login }.map(\.id)
            return Account(
                id: p.id, name: p.displayName, isDefault: p.isDefault, configDir: p.configDir,
                folders: routes.filter { $0.profileId == p.id }.map(\.folder),
                usage: snapshots[p.id].map { usage($0, cap: policy.caps[p.id], policy: policy, now: now) },
                history: (history[p.id] ?? []).filter { now.timeIntervalSince($0.at) <= UsageHistory.retention },
                statusline: statusline.isInstalled(for: p),
                running: assessed.filter { $0.actualProfileId == p.id }.count,
                sameLoginAs: twins,
                autoUnavailable: policy.unavailable.contains(p.id),
                organization: plans.isOrganization(p),
                autoMovesAllowed: policy.organizationMoves.contains(p.id))
        }

        // Folders the windows show: assigned ones, ones with a model or tool servers set, recently opened ones, ones with open chats, and `also`.
        let resolver = Resolver(env: env)
        let windows = openWindows(assessed, resolver: resolver)
        let recent = RecentWorkspaces(env: env).folders(limit: 30).map(\.path)
        var paths: [String] = []
        let models = FolderModels(env: env)
        let servers = FolderServers(env: env)
        let leftOut = servers.choices()
        for p in routes.map(\.folder) + models.all().map(\.folder) + leftOut.folders + windows.map(\.folder) + recent + also where !paths.contains(p) { paths.append(p) }
        let folders = paths.map { path -> Folder in
            let key = PathNormalizer.normalize(path, caseInsensitive: env.caseInsensitivePaths)?.key
            let exact = routes.first { PathNormalizer.normalize($0.folder, caseInsensitive: env.caseInsensitivePaths)?.key == key }
            return Folder(
                path: path, exact: exact?.profileId,
                resolution: resolved(resolver.resolve(cwd: path, record: false), routes: routes),
                assigned: exact != nil, recent: recent.contains(path),
                openIn: editors(openIn: path, assessed), runsOn: models.report(for: path, at: now),
                autoAccounts: resolver.autoAccounts(cwd: path, now: now), leftOutServers: leftOut.choice(for: path))
        }

        let ranked = HeadroomAdvisor.rank(profiles: profiles, snapshots: snapshots, now: now)
        let focus = ranked.last(where: { $0.peakPercentage != nil })?.profile ?? profiles.first { !$0.isDefault } ?? profiles.first

        // The finding: the most urgent forecast across accounts.
        var best: (Profile, PaceForecast, Double)?
        for p in profiles {
            for kind in [UsageWindow.Kind.fiveHour, .sevenDay] {
                guard let w = snapshots[p.id]?.window(kind), let f = PaceForecast.forecast(w, now: now) else { continue }
                let u = Forecast(f).urgency
                if u > 0, u > (best?.2 ?? 0) { best = (p, f, u) }
            }
        }
        let finding = best.map { p, f, _ in
            Finding(profileId: p.id, kind: f.kind.rawValue, key: "\(p.id)|\(f.kind.rawValue)|\(Int(f.resetsAt.timeIntervalSince1970))")
        }

        var report = StateReport(
            schema: schema, generatedAt: now, platform: platformName, home: env.home.path,
            accounts: accounts, routesProblem: routesProblem,
            loginChanges: LoginWatch(env: env).observe(profiles, now: now).map {
                LoginChange(profileId: $0.profileId, from: $0.from.label, to: $0.to.label, at: $0.at)
            },
            mcpLogins: mcpLogins(env: env, folders: folders.map(\.path)),
            delegate: Delegates(env: env).state(now: now),
            folders: folders,
            sessions: assessed.map(session),
            openWindows: windows,
            headroom: ranked.map { Headroom(profileId: $0.profile.id, peak: $0.peakPercentage) },
            focusProfileId: focus?.id, finding: finding,
            lastCapture: snapshots.values.map(\.capturedAt).max(),
            setup: setup(env: env),
            policy: Policy(
                unassigned: policy.unassigned, threshold: policy.threshold, runOutMinutes: policy.runOutMinutes,
                moveOpenChats: policy.moveOpenChats, resumeChats: policy.resumeChats,
                order: policy.ordered(profiles).map(\.id), unavailable: policy.unavailable),
            stoppedChats: stoppedChats(env: env, profiles: profiles, snapshots: snapshots, policy: policy, now: now),
            launches: LaunchLog(env: env).tail(50).reversed())
        report.folderModelsProblem = models.problem
        report.folderModelChoices = models.choices()
        report.folderServersProblem = servers.problem
        LeftOutServers.removeUnused(env: env)
        report.mcpServer = McpServerState(installed: McpLogins(env: env).ownServer() != nil, opsBot: OpsBot(env: env).current()?.name)
        return report
    }

    static func mcpLogins(env: SBEnvironment, folders: [String]) -> McpLoginsState {
        let logins = McpLogins(env: env)
        try? logins.sync()
        return McpLoginsState(
            servers: logins.status(), candidates: logins.candidates(), folders: logins.folderServers(folders),
            local: McpScopes(env: env).local())
    }

    static var platformName: String {
        #if os(Linux)
        return "linux"
        #else
        return "macos"
        #endif
    }

    static func usage(_ s: UsageSnapshot, cap: AccountCap?, policy: AutoPolicy, now: Date) -> Usage {
        let reached = cap?.reached(in: s, now: now)
        let windows = s.windows.map { w in
            Window(
                kind: w.kind.rawValue, used: w.effectivePercentage(at: now), reported: w.usedPercentage,
                resetsAt: w.resetsAt, forecast: PaceForecast.forecast(w, now: now).map(Forecast.init),
                cap: cap?.limit(for: w.kind), capReached: reached?.kind == w.kind)
        }
        return Usage(
            capturedAt: s.capturedAt, model: s.model, peak: s.peakPercentage(at: now), windows: windows,
            outOfRoom: policy.isOutOfRoom(s, now: now))
    }

    public static func resolved(_ r: Resolution, routes: [Route], viaMainRepository: Bool = false) -> Resolved {
        switch r {
        case .unrouted:
            return Resolved(kind: "unrouted", profileId: nil, via: nil, auto: false, fromUnassignedChoice: false, message: nil)
        case .refused(let refusal):
            return Resolved(kind: "refused", profileId: nil, via: nil, auto: false, fromUnassignedChoice: false, message: refusal.message)
        case .routed(let p, let route):
            return Resolved(
                kind: "routed", profileId: p.id, via: route.folder, auto: route.profileId == Profile.autoID,
                fromUnassignedChoice: !routes.contains { $0.folder == route.folder }, message: nil,
                viaMainRepository: viaMainRepository)
        }
    }

    static func session(_ a: SessionAssessment) -> Session {
        let state: String
        var expected: String?
        switch a.state {
        case .matches: state = "matches"
        case .stale(let e):
            state = "stale"
            expected = e
        case .refusedNow: state = "refusedNow"
        case .unknownAccount: state = "unknownAccount"
        case .background: state = "background"
        }
        return Session(
            pid: a.session.pid, cwd: a.session.cwd, editor: a.session.editor?.rawValue, startedAt: a.session.startedAt,
            conversationId: a.session.conversationId, actualProfileId: a.actualProfileId, state: state, expected: expected,
            herdrTerminal: a.session.herdr?.id, orca: a.session.orca.map { $0.isChat ? "chat" : "terminal" })
    }

    /// Chats grouped by the folder that decides their account (the assigned folder, or the chat's
    /// own folder when nothing is assigned). Background helpers are not windows.
    static func openWindows(_ sessions: [SessionAssessment], resolver: Resolver) -> [OpenWindow] {
        var order: [String] = []
        var groups: [String: [Int32]] = [:]
        for a in sessions {
            guard let cwd = a.session.cwd, a.state != .background else { continue }
            var folder = cwd
            if case .routed(_, let route) = resolver.resolve(cwd: cwd, record: false) { folder = route.folder }
            if groups[folder] == nil { order.append(folder) }
            groups[folder, default: []].append(a.session.pid)
        }
        return order.map { OpenWindow(folder: $0, pids: groups[$0] ?? []) }
    }

    static func editors(openIn folder: String, _ sessions: [SessionAssessment]) -> [String] {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        let found = sessions.compactMap { a -> Editor? in
            guard let cwd = a.session.cwd, cwd == folder || cwd.hasPrefix(prefix) else { return nil }
            return a.session.editor
        }
        return Editor.allCases.filter(found.contains).map(\.rawValue)
    }

    static func setup(env: SBEnvironment) -> SetupState {
        let installer = VSCodeInstaller(env: env)
        let editors = Editor.allCases.map { e -> EditorState in
            let status = installer.status(of: e)
            var contract: ExtensionContract?
            if status != .editorNotFound { contract = ExtensionContract.check(editor: e, env: env) }
            let name: String
            var other: String?
            switch status {
            case .installed: name = "connected"
            case .notInstalled: name = "notConnected"
            case .otherWrapper(let v):
                name = "otherWrapper"
                other = v
            case .editorNotFound: name = "notFound"
            }
            var finding: String?
            switch contract?.finding {
            case .ok?: finding = "ok"
            case .extensionNotFound?: finding = "extensionNotFound"
            case .wrapperSettingMissing?: finding = "wrapperSettingMissing"
            case .wrapperScopeChanged?: finding = "wrapperScopeChanged"
            case nil: finding = nil
            }
            return EditorState(
                id: e.rawValue, name: e.displayName, status: name, otherWrapper: other,
                extensionVersion: contract?.extensionVersion, contract: finding)
        }
        let shim = ShellShim(env: env)
        let rc = shim.defaultRCFiles()
        let home = env.home.path
        #if os(Linux)
        let timer: Bool? = UsageTimer(env: env).isInstalled
        let startAtLogin: Bool? = LoginStart(env: env).isOn
        #else
        let timer: Bool? = nil
        let startAtLogin: Bool? = nil
        #endif
        let refresh = LimitsRefresh(env: env).last().map { r in
            LimitsRefreshState(
                at: r.at, by: r.by.rawValue,
                problems: r.accounts.filter { $0.value.outcome != .refreshed }.mapValues(\.outcome.rawValue))
        }
        var setup = SetupState(
            editors: editors, launcherInstalled: shim.isLauncherInstalled,
            shellConnected: rc.contains(where: RCFile.hasBlock(at:)),
            shellFiles: rc.map { $0.path.hasPrefix(home + "/") ? "~" + $0.path.dropFirst(home.count) : $0.path },
            usageTimer: timer,
            herdr: HerdrState(found: Herdr(env: env).isFound, on: AutoPolicyStore(env: env).current().herdr),
            orca: OrcaState(found: Orca(env: env).isInstalled, on: Orca(env: env).isOn))
        setup.startAtLogin = startAtLogin
        setup.limitsRefresh = refresh
        return setup
    }

    /// Read-only: what the resume log knows about each chat stopped by a limit or paused at a cap.
    static func stoppedChats(
        env: SBEnvironment, profiles: [Profile], snapshots: [String: UsageSnapshot], policy: AutoPolicy, now: Date
    ) -> [StoppedChat] {
        ChatResumes(env: env).scan(profiles: profiles, snapshots: snapshots, caps: policy.caps, record: false, now: now)
            .chats.map { row($0, now: now) }
    }

    /// One stopped chat as the JSON contract shows it.
    static func row(_ c: SpilloverCore.StoppedChat, now: Date) -> StoppedChat {
        StoppedChat(
            conversationId: c.stop.conversationId, title: c.stop.title, cwd: c.stop.cwd,
            stoppedAt: c.stop.stoppedAt, profileId: c.stop.profileId, targetProfileId: c.targetProfileId,
            problem: c.problem, pausedAtCap: c.pausedAtCap, expected: c.expected, roomSince: c.entry.roomSince,
            attemptedAt: c.entry.attemptedAt, outcome: c.entry.outcome, tries: c.entry.tries,
            retrying: c.entry.isRetrying, missed: LimitResumeLog.isMissed(c.entry, now: now))
    }
}
