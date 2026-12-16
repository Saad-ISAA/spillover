import Foundation

/// What Setup's Connections shows for Herdr or Orca: what Spillover uses to reach it (found by
/// itself or chosen by the person), whether it answers, and what it holds: Herdr's spaces and the
/// chats in their tabs, Orca's workspaces, chats and bots, each with the account its folder
/// routes to. Reading it changes nothing.
public struct ConnectionReport: Codable, Equatable, Sendable {
    public enum Tool: String, Codable, Sendable, CaseIterable {
        case herdr, orca
    }

    /// One input Spillover needs, and where its value came from.
    public struct Setting: Codable, Equatable, Sendable {
        public let key: String
        public let label: String
        public let value: String?
        /// chosen (in Setup), environment, found, or missing.
        public let source: String
    }

    /// The account a folder's chats start on.
    public struct Account: Codable, Equatable, Sendable {
        /// The account's id, `auto` for an Auto folder, nil when no route covers the folder.
        public let profileId: String?
        public let name: String
        /// route, auto, mainRepository (a worktree routed through its main repository),
        /// unrouted, or refused.
        public let source: String
        /// The folder whose route applies, when one does.
        public let routeFolder: String?
    }

    public struct Chat: Codable, Equatable, Sendable {
        /// Herdr: the terminal's address. Orca: the agent's session id.
        public let id: String
        public let title: String
        /// Herdr: the tab it is in.
        public let tab: String?
        /// claude, or another program; Orca: chat or terminal.
        public let kind: String
        /// Its status word (idle, working, done, blocked; Orca: working, blocked, waiting, done).
        public let state: String?
        public let conversationId: String?
        public let folder: String?
        public let account: Account?
        /// A Herdr chat Spillover can move into Orca now (an idle Claude chat).
        public let movable: Bool
    }

    /// A Herdr space or an Orca workspace.
    public struct Space: Codable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let folder: String?
        public let account: Account?
        public let chats: [Chat]
    }

    public struct Bot: Codable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let agent: String
        public let purpose: String?
        public let paused: Bool
        public let chats: Int
    }

    public let tool: Tool
    public var reachable: Bool
    /// It is not on this computer, as far as Spillover can tell, and nobody said where it is: nothing
    /// is wrong. False when it is there but does not answer, or when a chosen path is wrong.
    public var notFound = false
    /// Why it is not reachable, in a sentence.
    public var reason: String?
    public var version: String?
    public var settings: [Setting]
    public var spaces: [Space]
    public var bots: [Bot]

    public var message: String {
        let name = tool == .herdr ? "Herdr" : "Orca"
        if notFound { return "\(name): not found" }
        guard reachable else { return "\(name) is not reachable: \(reason ?? "no answer")." }
        let chats = spaces.reduce(0) { $0 + $1.chats.count }
        let places = tool == .herdr ? "space" : "workspace"
        var text = "\(name)\(version.map { " \($0)" } ?? "") is reachable: \(Self.count(spaces.count, places)), \(Self.count(chats, "chat"))"
        if tool == .orca { text += ", \(Self.count(bots.count, "bot"))" }
        return text + "."
    }

    static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}

/// Setup's Connections: finds what Herdr and Orca need, saves what the person chooses, and checks
/// them read-only. Herdr and Orca are only reached through `Herdr` and `Orca`, and accounts only
/// through `Resolver`.
public struct Connections {
    let env: SBEnvironment
    let runner: CommandRunning

    public init(env: SBEnvironment, runner: CommandRunning = SystemCommandRunner()) {
        self.env = env
        self.runner = runner
    }

    // MARK: Settings

    /// Saves the person's choices for one tool (nil leaves a choice as it is; an empty string
    /// clears it, so Spillover finds it again). `reset` clears every choice for the tool first.
    public func choose(_ tool: ConnectionReport.Tool, values: [String: String?], reset: Bool = false) throws {
        let store = ConnectionSettingsStore(env: env)
        var s = store.load()
        if reset {
            switch tool {
            case .herdr: s.herdr = .init()
            case .orca: s.orca = .init()
            }
        }
        for (key, value) in values {
            guard let value else { continue }
            switch (tool, key) {
            case (.herdr, "hc"): s.herdr.hc = value
            case (.herdr, "socket"): s.herdr.socket = value
            case (.orca, "data"): s.orca.dataDir = value
            case (.orca, "profile"): s.orca.profile = value
            case (.orca, "cli"): s.orca.cli = value
            default: continue
            }
        }
        try store.save(s)
    }

    // MARK: Checking (read-only)

    public func check(_ tool: ConnectionReport.Tool) -> ConnectionReport {
        switch tool {
        case .herdr: return checkHerdr()
        case .orca: return checkOrca()
        }
    }

    func checkHerdr() -> ConnectionReport {
        let chosen = ConnectionSettingsStore(env: env).load().herdr
        let herdr = Herdr(env: env, runner: runner)
        let hc = herdr.executable()
        let envSocket = env.processEnv[Herdr.socketKey].flatMap { $0.isEmpty ? nil : $0 }
        let settings = [
            setting("hc", "hc command", chosen: chosen.hc, found: hc),
            ConnectionReport.Setting(
                key: "socket", label: "Core socket", value: chosen.socket ?? envSocket,
                source: chosen.socket != nil ? "chosen" : envSocket != nil ? "environment" : "found"),
        ]
        var report = ConnectionReport(tool: .herdr, reachable: false, settings: settings, spaces: [], bots: [])
        guard hc != nil else {
            report.notFound = chosen == .init()
            report.reason = chosen.hc.map { "\($0) is not an executable file" }
                ?? "Herdr's hc command was not found on PATH or in ~/.local/bin"
            return report
        }
        do {
            report.version = try herdr.serverVersion()
            let terminals = try herdr.terminals()
            report.reachable = true
            report.spaces = Self.herdrSpaces(terminals, account: accountLookup())
        } catch {
            report.reason = "herdr-core did not answer (\(Redaction.scrub(error.localizedDescription)))"
        }
        return report
    }

    func checkOrca() -> ConnectionReport {
        let chosen = ConnectionSettingsStore(env: env).load().orca
        let orca = Orca(env: env, runner: runner)
        let paths = orca.paths
        let cli = orca.executable()
        let hasIndex = FileManager.default.fileExists(atPath: paths.profileIndex.path)
        let profile = paths.activeProfile()
        let envData = env.processEnv["ORCA_USER_DATA_PATH"].flatMap { $0.hasPrefix("/") ? $0 : nil }
        let settings = [
            ConnectionReport.Setting(
                key: "data", label: "Data folder", value: paths.dataDir.path,
                source: chosen.dataDir != nil ? "chosen" : envData != nil ? "environment" : hasIndex ? "found" : "missing"),
            ConnectionReport.Setting(
                key: "profile", label: "Profile", value: profile?.id ?? chosen.profile,
                source: profile == nil ? "missing" : profile?.source == "chosen" ? "chosen" : "found"),
            setting("cli", "Orca command", chosen: chosen.cli, found: cli),
        ]
        var report = ConnectionReport(tool: .orca, reachable: false, settings: settings, spaces: [], bots: [])
        guard cli != nil else {
            report.notFound = chosen == .init() && !orca.isInstalled
            report.reason = chosen.cli.map { "\($0) is not an executable file" }
                ?? Orca.notFoundReason
            return report
        }
        if chosen.profile != nil, profile?.source != "chosen" {
            report.reason = "Orca profile \(chosen.profile ?? "") has no state database in \(paths.dataDir.path)"
            return report
        }
        report.version = orca.version()
        guard orca.serves() else {
            report.reason = "Orca's runtime is not running or not reachable (start Orca, then check again)"
            return report
        }
        do {
            let workspaces = try orca.workspaces()
            let agents = (try? orca.agents()) ?? []
            report.bots = ((try? orca.bots()) ?? []).map {
                ConnectionReport.Bot(id: $0.id, name: $0.name, agent: $0.agent, purpose: $0.specialty, paused: $0.paused, chats: $0.chats)
            }
            report.reachable = true
            report.spaces = Self.orcaSpaces(workspaces, agents: agents, account: accountLookup())
        } catch {
            report.reason = "Orca did not list its workspaces (\(Redaction.scrub(error.localizedDescription)))"
        }
        return report
    }

    private func setting(_ key: String, _ label: String, chosen: String?, found: String?) -> ConnectionReport.Setting {
        ConnectionReport.Setting(
            key: key, label: label, value: chosen ?? found, source: chosen != nil ? "chosen" : found != nil ? "found" : "missing")
    }

    // MARK: Pulling in (pure, tested)

    /// The account a folder routes to, as the Resolver decides it (without remembering an Auto
    /// choice: this only looks).
    func accountLookup() -> (String) -> ConnectionReport.Account {
        let resolver = Resolver(env: env)
        let profiles = (try? ProfileStore(env: env).all()) ?? []
        var cache: [String: ConnectionReport.Account] = [:]
        return { folder in
            if let known = cache[folder] { return known }
            let (resolution, viaMain) = resolver.explain(cwd: folder, record: false)
            let account = Self.account(resolution, viaMainRepository: viaMain, profiles: profiles)
            cache[folder] = account
            return account
        }
    }

    static func account(_ resolution: Resolution, viaMainRepository: Bool, profiles: [Profile]) -> ConnectionReport.Account {
        switch resolution {
        case .unrouted:
            return .init(profileId: nil, name: "Not assigned (Claude's own login)", source: "unrouted", routeFolder: nil)
        case .refused(let refusal):
            return .init(profileId: nil, name: refusal.message, source: "refused", routeFolder: nil)
        case .routed(let profile, let route):
            if route.profileId == Profile.autoID {
                return .init(profileId: Profile.autoID, name: "Auto (now \(profile.displayName))", source: "auto", routeFolder: route.folder)
            }
            let name = profiles.first { $0.id == route.profileId }?.displayName ?? profile.displayName
            return .init(
                profileId: route.profileId, name: name, source: viaMainRepository ? "mainRepository" : "route",
                routeFolder: route.folder)
        }
    }

    /// Herdr's spaces in the order Herdr lists them, each with its terminals; a terminal with no
    /// space label goes under "Other", and the ones hc gave no details of under "Unknown". A
    /// space's folder is the one most of its terminals are in.
    static func herdrSpaces(_ terminals: [Herdr.TerminalInfo], account: (String) -> ConnectionReport.Account) -> [ConnectionReport.Space] {
        func chats(_ members: [Herdr.TerminalInfo]) -> [ConnectionReport.Chat] {
            members.map { t in
                ConnectionReport.Chat(
                    id: t.address, title: t.title, tab: t.tab, kind: t.isClaude ? "claude" : (t.argv.first.map { ($0 as NSString).lastPathComponent } ?? "terminal"),
                    state: t.status, conversationId: t.isClaude ? t.conversationId : nil, folder: t.cwd,
                    account: t.cwd.map(account), movable: t.isClaude && t.isIdle && t.cwd != nil)
            }
        }
        let spaces = bySpace(terminals).map { space, members in
            let folder = mostCommon(members.compactMap(\.cwd))
            return ConnectionReport.Space(
                id: space ?? "-", name: space ?? "Other", folder: folder, account: folder.map(account), chats: chats(members))
        }
        let unread = terminals.filter(\.unread)
        return spaces + (unread.isEmpty ? [] : [.init(id: "?", name: "Unknown", folder: nil, account: nil, chats: chats(unread))])
    }

    /// Live terminals by space, in the order Herdr lists them; nil: the ones in no space. The
    /// unread ones are left out: their space is not known.
    static func bySpace(_ terminals: [Herdr.TerminalInfo]) -> [(space: String?, terminals: [Herdr.TerminalInfo])] {
        var out: [(space: String?, terminals: [Herdr.TerminalInfo])] = []
        for t in terminals where t.state != "finished" && !t.unread {
            if let i = out.firstIndex(where: { $0.space == t.space }) { out[i].terminals.append(t) } else { out.append((t.space, [t])) }
        }
        return out
    }

    /// Orca's workspaces by folder, each with the agents open in it; workspaces with no agent
    /// come after those with one.
    static func orcaSpaces(
        _ workspaces: [Orca.Workspace], agents: [Orca.Agent], account: (String) -> ConnectionReport.Account
    ) -> [ConnectionReport.Space] {
        let spaces = workspaces.map { w in
            let chats = agents.filter { $0.worktreeId == w.id }.map { a in
                ConnectionReport.Chat(
                    id: a.sessionId ?? "", title: a.title ?? a.agent, tab: nil, kind: a.kind, state: a.state,
                    conversationId: nil, folder: w.path, account: account(w.path), movable: false)
            }
            return ConnectionReport.Space(id: w.id, name: w.name, folder: w.path, account: account(w.path), chats: chats)
        }
        return spaces.filter { !$0.chats.isEmpty } + spaces.filter { $0.chats.isEmpty }
    }

    static func mostCommon(_ values: [String]) -> String? {
        var counts: [String: Int] = [:]
        for v in values { counts[v, default: 0] += 1 }
        return values.first { counts[$0] == counts.values.max() }
    }
}
