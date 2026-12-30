import Foundation

/// A Claude process Orca started, as its parent processes and environment show it.
public struct OrcaChat: Equatable, Sendable, Codable {
    /// `ORCA_AGENT_SESSION_ID`: the chat's Orca session id (a bare UUID), when Orca set it.
    public let sessionId: String?
    /// `ORCA_STRUCTURED_SESSION=1`: an Orca chat, which Orca starts again by itself on its next
    /// message. A terminal agent (a claude typed into an Orca terminal) does not have it.
    public let structured: Bool
    /// `ORCA_TERMINAL_HANDLE`: the Orca terminal it runs in, when it runs in one.
    public let terminal: String?

    public init(sessionId: String?, structured: Bool, terminal: String? = nil) {
        self.sessionId = sessionId
        self.structured = structured
        self.terminal = terminal
    }

    /// An Orca chat (not a terminal agent): ending its process is safe, Orca starts it again.
    public var isChat: Bool { structured }
}

/// One process above a Claude process: its short name and its program path.
public struct ProcessAncestor: Equatable, Sendable {
    public let name: String
    public let path: String?

    public init(name: String, path: String?) {
        self.name = name
        self.path = path
    }
}

/// The one place that talks to Orca (orca.dev) through its `orca-ide` command, and knows where
/// Orca keeps its data. Only these commands are used: `orca-ide agent list --json` (of which only
/// each agent's `orcaSessionId`, `kind`, `agent` and `state` are read), `orca-ide agent send <id>
/// <text> --json` (to an Orca chat only, never a terminal agent), and `orca-ide status --json`
/// (whether its runtime is reachable).
///
/// For Setup's Connections, read-only: `orca-ide --version`, `repo list --json`, `worktree list
/// --json` and `bot list --json` (ids, names, folders and chat counts only). Moving a Herdr chat
/// in uses `terminal create` (in the chat's workspace, running Spillover's claude to resume it),
/// `terminal read` (to answer Claude's questions on the way), `terminal send` and, to undo it,
/// `terminal close`.
///
/// The person can choose Orca's data folder, profile and `orca-ide` in Setup (`ConnectionSettings`).
public struct Orca: Sendable {
    public static let sessionKey = "ORCA_AGENT_SESSION_ID"
    public static let structuredKey = "ORCA_STRUCTURED_SESSION"
    public static let terminalKey = "ORCA_TERMINAL_HANDLE"
    /// Environment variables the session scanner keeps from a Claude process for this.
    public static let keptVariables: Set<String> = [sessionKey, structuredKey, terminalKey]
    /// How `orca-ide` names a session id.
    public static let sessionPrefix = "orca_session_id:"

    public enum Failure: Error, Equatable, LocalizedError {
        case notFound
        /// No open Orca chat has this session id (it was closed), or it is a terminal agent.
        case noSuchChat
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .notFound: return Orca.notFoundReason + "."
            case .noSuchChat: return "Orca has no open chat with that id."
            case .failed(let why): return "orca-ide: \(why)"
            }
        }
    }

    private let env: SBEnvironment
    private let runner: CommandRunning

    public init(env: SBEnvironment, runner: CommandRunning = SystemCommandRunner()) {
        self.env = env
        self.runner = runner
    }

    // MARK: Recognising Orca's chats (pure, tested)

    /// Pure rule (tested): whether a process is part of Orca: its program runs from Orca's own
    /// folders (`/opt/orca-server/…`, its `orcad` bundle, `~/.config/orca/cli/`, `Orca.app`).
    /// Orca's processes there are named `orcad`, `orca-ide`, `orca-agents` (node),
    /// `orca-terminal-host` and `orca-provider-exec`, but a name alone never counts: OrCAD,
    /// orca-slicer or GNOME's `orca` screen reader are not Orca.
    public static func isOrcaProcess(_ p: ProcessAncestor) -> Bool {
        p.path.map(isOrcaPath) ?? false
    }

    /// Orca's own install folders.
    static func isOrcaPath(_ path: String) -> Bool {
        path.contains("/orca-server/") || path.contains("/orcad/") || path.contains("/.config/orca/cli/")
            || path.contains("/Orca.app/")
    }

    /// Pure rule (tested): the Orca chat a Claude process belongs to: nil unless one of its parent
    /// processes is Orca's. The environment only adds what Orca told the chat.
    public static func chat(environment: [String: String], ancestors: [ProcessAncestor]) -> OrcaChat? {
        guard ancestors.contains(where: isOrcaProcess) else { return nil }
        let id = environment[sessionKey].flatMap(bareSessionId)
        let terminal = environment[terminalKey].flatMap { $0.isEmpty || $0.count > 200 ? nil : $0 }
        return OrcaChat(sessionId: id, structured: environment[structuredKey] == "1", terminal: terminal)
    }

    /// A session id without `orca_session_id:`, or nil when it is not a UUID.
    public static func bareSessionId(_ raw: String) -> String? {
        let id = raw.hasPrefix(sessionPrefix) ? String(raw.dropFirst(sessionPrefix.count)) : raw
        return UUID(uuidString: id) == nil ? nil : id.lowercased()
    }

    // MARK: Where Orca is

    /// Orca's data folder: `ORCA_USER_DATA_PATH` when set (Orca's own setting, which its server
    /// unit and its chats carry), else the usual place on this system that holds Orca's profile
    /// index.
    public var dataDir: URL {
        if let chosen = settings.dataDir { return URL(fileURLWithPath: chosen, isDirectory: true) }
        if let set = env.processEnv["ORCA_USER_DATA_PATH"], set.hasPrefix("/") {
            return URL(fileURLWithPath: set, isDirectory: true)
        }
        let candidates = Self.dataDirCandidates(home: env.home, processEnv: env.processEnv)
        let fm = FileManager.default
        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent(OrcaPaths.profileIndexName).path) }
            ?? candidates[0]
    }

    static func dataDirCandidates(home: URL, processEnv: [String: String]) -> [URL] {
        var out: [URL] = []
        if let xdg = processEnv["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
            out.append(URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("orca", isDirectory: true))
        }
        out.append(home.appendingPathComponent(".config/orca", isDirectory: true))
        #if os(macOS)
        out.append(home.appendingPathComponent("Library/Application Support/orca", isDirectory: true))
        out.append(home.appendingPathComponent("Library/Application Support/Orca", isDirectory: true))
        #endif
        return out
    }

    public var paths: OrcaPaths { OrcaPaths(dataDir: dataDir, chosenProfile: settings.profile) }

    private var settings: ConnectionSettings.OrcaChoice { ConnectionSettingsStore(env: env).load().orca }

    #if os(macOS)
    static let notFoundReason = "Orca's command was not found (Orca.app in Applications, or orca-ide on the PATH)"
    #else
    static let notFoundReason = "Orca's orca-ide command was not found (PATH, Orca's cli/bin, the Orca server package)"
    #endif

    /// `orca-ide` on the PATH, else in Orca's own `cli/bin` folder, else where the Orca server
    /// package puts it. On macOS also the app's own command, which is named `orca`.
    public func executable() -> String? {
        let fm = FileManager.default
        if let chosen = settings.cli { return fm.isExecutableFile(atPath: chosen) ? chosen : nil }
        var dirs = (env.processEnv["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs.append(dataDir.appendingPathComponent("cli/bin").path)
        dirs.append("/opt/orca-server/bin")
        for dir in dirs where !dir.isEmpty {
            let path = (dir as NSString).appendingPathComponent("orca-ide")
            if fm.isExecutableFile(atPath: path) { return path }
        }
        #if os(macOS)
        return Self.appCommands(home: env.home, accountHome: Self.accountHome).first { fm.isExecutableFile(atPath: $0) }
        #else
        return nil
        #endif
    }

    #if os(macOS)
    /// Orca.app's command in the two places apps are installed. Only inside the app: `orca` on the
    /// PATH can be another program. A run with another home folder (a test, a demo) must not reach
    /// this account's Orca, so it looks in its own Applications folder only.
    static func appCommands(home: URL, accountHome: String?) -> [String] {
        let own = home.appendingPathComponent("Applications").path
        let shared = accountHome == home.standardizedFileURL.path ? ["/Applications"] : []
        return (shared + [own]).map { $0 + "/Orca.app/Contents/Resources/bin/orca" }
    }

    /// The account's real home folder, whatever HOME says.
    private static var accountHome: String? {
        getpwuid(getuid()).flatMap { $0.pointee.pw_dir }.map { URL(fileURLWithPath: String(cString: $0)).standardizedFileURL.path }
    }
    #endif

    public var isFound: Bool { executable() != nil }

    /// Orca is here: its command, or its data folder with a profile index.
    public var isInstalled: Bool {
        isFound || FileManager.default.fileExists(atPath: paths.profileIndex.path)
    }

    /// Spillover's Orca setup is on (`spillover orca on`): Orca's chats start through
    /// Spillover's claude, so they can be moved and resumed.
    public var isOn: Bool { OrcaSetupRecordStore(env: env).load() != nil }

    // MARK: orca-ide

    /// An agent as `orca-ide agent list --json` lists it.
    public struct Agent: Equatable, Sendable {
        /// Bare UUID (nil until a terminal agent first reports to Orca).
        public let sessionId: String?
        /// chat or terminal.
        public let kind: String
        public let agent: String
        /// working, blocked, waiting or done.
        public let state: String
        /// The Orca workspace (worktree) it is open in, and its tab title, when Orca said.
        public var worktreeId: String? = nil
        public var title: String? = nil

        public var isChat: Bool { kind == "chat" }
        /// blocked and waiting both mean the agent needs a person.
        public var needsAPerson: Bool { state == "blocked" || state == "waiting" }
    }

    public func agents() throws -> [Agent] {
        Self.parseAgents(try run(["agent", "list", "--json"]))
    }

    /// Pure rule (tested): `result.agents` of `orca-ide agent list --json`; only the four fields,
    /// and where it is open (workspace and title).
    static func parseAgents(_ json: String) -> [Agent] {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
            let result = obj["result"] as? [String: Any], let list = result["agents"] as? [[String: Any]]
        else { return [] }
        return list.compactMap { a in
            guard let kind = a["kind"] as? String else { return nil }
            return Agent(
                sessionId: (a["orcaSessionId"] as? String).flatMap(bareSessionId), kind: kind,
                agent: a["agent"] as? String ?? "", state: a["state"] as? String ?? "",
                worktreeId: (a["worktreeId"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                title: (a["title"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    /// Sends `text` to the Orca chat `sessionId` names, as a person's message would be (a busy
    /// chat queues it). Refused unless Orca lists that id as an open chat.
    public func send(_ text: String, toChat sessionId: String) throws {
        guard let id = Self.bareSessionId(sessionId) else { throw Failure.noSuchChat }
        // orca-ide does not document `--` before a message, so a message that could be read as an
        // option is never sent.
        guard !text.isEmpty, !text.hasPrefix("-") else { throw Failure.failed("a message must not start with -") }
        guard let agent = try agents().first(where: { $0.sessionId == id }), agent.isChat else { throw Failure.noSuchChat }
        try run(["agent", "send", Self.sessionPrefix + id, text, "--json"])
    }

    /// The chat's state as Orca lists it, or nil when it is not an open chat.
    public func chatState(_ sessionId: String) -> Agent? {
        guard let id = Self.bareSessionId(sessionId), let list = try? agents() else { return nil }
        return list.first { $0.sessionId == id && $0.isChat }
    }

    /// Orca's runtime answers (`orca-ide status --json`: `result.runtime.reachable`).
    public func serves() -> Bool {
        guard let out = try? run(["status", "--json"], timeout: 20) else { return false }
        return Self.parseServes(out)
    }

    static func parseServes(_ json: String) -> Bool {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
            let result = obj["result"] as? [String: Any], let runtime = result["runtime"] as? [String: Any]
        else { return false }
        return runtime["reachable"] as? Bool == true
    }

    // MARK: Listing (read-only, for Setup's Connections)

    /// A workspace: an Orca worktree, or a project folder Orca opens as one. Its id is Orca's
    /// worktree id, `<repo id>::<folder>`, which agents name as their `worktreeId`.
    public struct Workspace: Equatable, Sendable, Codable {
        public let id: String
        public let repoId: String
        public let name: String
        public let path: String
        public let branch: String?

        /// How `orca-ide terminal create --worktree` names it.
        public var selector: String { "id:\(repoId)::\(path)" }
    }

    public struct Bot: Equatable, Sendable, Codable {
        public let id: String
        public let name: String
        public let agent: String
        public let specialty: String?
        public let paused: Bool
        public let chats: Int
        /// The other computer it lives on; nil: this one.
        public var server: Server? = nil
    }

    public struct Server: Equatable, Sendable, Codable {
        /// Nil when Orca named it in no way Spillover can read.
        public let name: String?
    }

    /// Orca's version: what its runtime reports, else `orca-ide --version`.
    public func version() -> String? {
        if let out = try? run(["status", "--json"], timeout: 20), let v = Self.parseAppVersion(out) { return v }
        guard let out = try? run(["--version"], timeout: 10) else { return nil }
        let first = out.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return first.first?.isNumber == true && first.count < 40 ? first : nil
    }

    static func parseAppVersion(_ json: String) -> String? {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
            let result = obj["result"] as? [String: Any], let runtime = result["runtime"] as? [String: Any],
            let v = runtime["appVersion"] as? String, !v.isEmpty
        else { return nil }
        return v
    }

    /// Worktrees, then project folders that are not one (`repo list`), by folder.
    public func workspaces() throws -> [Workspace] {
        Self.parseWorkspaces(worktrees: try run(["worktree", "list", "--json"]), repos: try run(["repo", "list", "--json"]))
    }

    /// Pure rule (tested).
    static func parseWorkspaces(worktrees: String, repos: String) -> [Workspace] {
        func list(_ json: String, _ key: String) -> [[String: Any]] {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
                let result = obj["result"] as? [String: Any]
            else { return [] }
            return result[key] as? [[String: Any]] ?? []
        }
        var out: [Workspace] = []
        var repoNames: [String: String] = [:]
        for r in list(repos, "repos") {
            if let id = r["id"] as? String, let name = r["displayName"] as? String, !name.isEmpty { repoNames[id] = name }
        }
        for w in list(worktrees, "worktrees") where w["isArchived"] as? Bool != true {
            guard let id = w["id"] as? String, let repo = w["repoId"] as? String, let path = w["path"] as? String,
                path.hasPrefix("/")
            else { continue }
            // A repository's main worktree goes by the repository's name; another by both.
            let own = (w["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (path as NSString).lastPathComponent
            let name: String
            if let repoName = repoNames[repo] {
                name = w["isMainWorktree"] as? Bool == true || own == repoName ? repoName : "\(repoName) / \(own)"
            } else {
                name = own
            }
            out.append(Workspace(id: id, repoId: repo, name: name, path: path, branch: w["branch"] as? String))
        }
        let known = Set(out.map(\.path))
        for r in list(repos, "repos") {
            guard let id = r["id"] as? String, let path = r["path"] as? String, path.hasPrefix("/"), !known.contains(path)
            else { continue }
            let name = (r["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (path as NSString).lastPathComponent
            out.append(Workspace(id: "\(id)::\(path)", repoId: id, name: name, path: path, branch: nil))
        }
        return out.sorted { $0.path < $1.path }
    }

    public func bots() throws -> [Bot] {
        guard let list = Self.parseBots(try run(["bot", "list", "--json"])) else { throw Failure.failed("bot list did not answer with a list") }
        return list
    }

    /// This computer's bot folders by bot id: `~/.orca/bots/<folder>/bot.json` carries the `id`. More
    /// than one folder for an id means none of them is certain.
    func botFolders() -> [String: [String]] {
        let root = env.home.appendingPathComponent(".orca/bots", isDirectory: true)
        var out: [String: [String]] = [:]
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted() {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("bot.json")),
                let bot = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let id = bot["id"] as? String, !id.isEmpty,
                let path = PathNormalizer.normalize(folder.path, caseInsensitive: env.caseInsensitivePaths)
            else { continue }
            out[id, default: []].append(path.display)
        }
        return out
    }

    /// Pure rule (tested): `result.bots`; only names, agent, purpose, paused, the chat count and
    /// the computer. Without `server` (or null) a bot is this computer's; with anything else there
    /// it is another's. Nil when there is no list.
    static func parseBots(_ json: String) -> [Bot]? {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
            let result = obj["result"] as? [String: Any], let list = result["bots"] as? [[String: Any]]
        else { return nil }
        return list.compactMap { b in
            guard let id = b["id"] as? String else { return nil }
            return Bot(
                id: id, name: b["name"] as? String ?? id, agent: b["agent"] as? String ?? "",
                specialty: (b["specialty"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                paused: b["paused"] as? Bool ?? false,
                chats: ((b["chats"] as? [String: Any])?["count"] as? NSNumber)?.intValue ?? 0,
                server: server(b["server"]))
        }
    }

    private static func server(_ value: Any?) -> Server? {
        guard let value, !(value is NSNull) else { return nil }
        let name = ((value as? [String: Any])?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Server(name: name.flatMap { $0.isEmpty ? nil : $0 })
    }

    // MARK: Which bot

    /// The name of the bot whose chat started this process. Orca's command finds it from the
    /// chat's session, so a process outside a bot's chat gets no name, whatever folder it is in.
    /// The session's values are passed on to Orca's own command, never read. `bot chats` because
    /// `bot tools`, which finds the bot the same way, first starts a Claude in the bot's folder to
    /// try its tools: many seconds, and no answer at all when that Claude is slow to end. The
    /// answer also lists the bot's chats; only the bot's name is taken from it.
    public func callingBot() throws -> String {
        let out = try run(["bot", "chats", "--json"], asCaller: true)
        guard let name = Self.parseCallingBot(out) else { throw Failure.failed("Orca did not name the chat's bot") }
        return name
    }

    /// Pure rule (tested): `result.bot` of `bot chats --json`.
    static func parseCallingBot(_ json: String) -> String? {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
            obj["ok"] as? Bool != false, let result = obj["result"] as? [String: Any],
            let name = result["bot"] as? String, !name.isEmpty
        else { return nil }
        return name
    }

    /// The id of this computer's bot of that name: a new bot given an old one's name has another.
    /// Throws when more than one has the name (in any case, as Orca reads names), since the name
    /// Orca gives for a chat would then not say which bot it is.
    public func botId(named name: String) throws -> String {
        let named = try bots().filter { $0.server == nil && $0.name.lowercased() == name.lowercased() }
        guard let bot = named.first else { throw Failure.failed("No bot named \(name)") }
        guard named.count == 1 else { throw Failure.failed("More than one bot is named \(name)") }
        return bot.id
    }

    /// Orca's key for the tools of the bot of that name (`hostMcpWorkspaceKey`, unique per bot).
    /// Slow, and it can fail on a busy computer (see `callingBot`), so not for a server's start.
    public func botKey(named name: String) throws -> String {
        let out = try run(["bot", "tools", "--json", "--bot", name])
        guard let key = Self.parseBotKey(out) else { throw Failure.failed("Orca did not name the bot's tools") }
        return key
    }

    /// Pure rule (tested): `result.hostMcpWorkspaceKey` of `bot tools --json`.
    static func parseBotKey(_ json: String) -> String? {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
            obj["ok"] as? Bool != false, let result = obj["result"] as? [String: Any],
            let key = result["hostMcpWorkspaceKey"] as? String, !key.isEmpty
        else { return nil }
        return key
    }

    // MARK: Terminals (moving a chat in)

    /// Opens a terminal tab in `workspace` running `command`; returns its handle.
    public func createTerminal(in workspace: String, title: String, command: String) throws -> String {
        let out = try run([
            "terminal", "create", "--worktree=\(workspace)", "--title=\(Self.tabTitle(title))", "--command=\(command)", "--json",
        ])
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any],
            let result = obj["result"] as? [String: Any], let terminal = result["terminal"] as? [String: Any],
            let handle = terminal["handle"] as? String, !handle.isEmpty
        else { throw Failure.failed("terminal create did not return a handle") }
        return handle
    }

    /// Pure rule (tested): a tab title Orca cannot read as anything else: no control characters,
    /// no leading dashes, at most 80 characters.
    static func tabTitle(_ title: String) -> String {
        let plain = String(String.UnicodeScalarView(title.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .lineSeparator
                && $0.properties.generalCategory != .paragraphSeparator
        }))
        let trimmed = plain.drop { $0 == "-" || $0.isWhitespace }.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Claude" : String(trimmed.prefix(80))
    }

    /// The terminal's screen, as lines.
    public func readTerminal(_ handle: String) throws -> [String] {
        let out = try run(["terminal", "read", "--terminal=\(handle)", "--screen", "--json"])
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any],
            let result = obj["result"] as? [String: Any], let terminal = result["terminal"] as? [String: Any]
        else { return [] }
        return terminal["tail"] as? [String] ?? []
    }

    /// Types `text` (keys such as an arrow are escape sequences) and, with `enter`, presses Enter.
    public func sendToTerminal(_ handle: String, text: String?, enter: Bool) throws {
        var args = ["terminal", "send", "--terminal=\(handle)"]
        if let text { args.append("--text=\(text)") }
        if enter { args.append("--enter") }
        try run(args + ["--json"])
    }

    public func closeTerminal(_ handle: String) throws {
        try run(["terminal", "close", "--terminal=\(handle)", "--json"])
    }

    @discardableResult
    private func run(_ args: [String], timeout: TimeInterval = 30, asCaller: Bool = false) throws -> String {
        guard let cli = executable() else { throw Failure.notFound }
        var environment = env.processEnv
        // Talk to Orca as an outside caller, never as the chat Spillover itself may run in
        // (except to ask which bot that chat is).
        if !asCaller {
            for key in ["ORCA_TERMINAL_HANDLE", "ORCA_AGENT_SESSION_ID", "ORCA_AGENT_SESSION_SPAWN_TOKEN", "ORCA_BOT_TOOLS_TOKEN"] {
                environment.removeValue(forKey: key)
            }
        }
        let result = runner.run(cli, args, env: environment, timeout: timeout)
        guard result.succeeded else {
            throw Failure.failed(result.timedOut ? "timed out" : Self.why(stdout: result.stdout, stderr: result.stderr) ?? "exit \(result.status)")
        }
        return result.stdout
    }

    /// Why a command failed, in Orca's own words: the message of its JSON answer
    /// (`{"ok": false, "error": {"message": …}}`), else what it printed. Nil when it printed
    /// nothing. The JSON itself is never shown.
    static func why(stdout: String, stderr: String) -> String? {
        for text in [stdout, stderr] {
            guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
                let answer = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any]
            else { continue }
            let message = (answer["error"] as? [String: Any])?["message"] as? String ?? answer["error"] as? String ?? ""
            return message.isEmpty ? noReason : Redaction.scrub(String(message.prefix(300)))
        }
        let why = (stderr.isEmpty ? stdout : stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        if why.hasPrefix("{") { return noReason }
        return why.isEmpty ? nil : Redaction.scrub(String(why.prefix(300)))
    }

    private static let noReason = "Orca gave no reason"
}

/// Files in Orca's data folder.
public struct OrcaPaths: Equatable, Sendable {
    public static let profileIndexName = "orca-profile-index.json"
    public let dataDir: URL
    /// The profile the person chose in Setup, used while it has a state database.
    public let chosenProfile: String?

    public init(dataDir: URL, chosenProfile: String? = nil) {
        self.dataDir = dataDir
        self.chosenProfile = chosenProfile
    }

    /// `{"activeProfileId": …, "profiles": [{"id": …}]}`.
    public var profileIndex: URL { dataDir.appendingPathComponent(Self.profileIndexName) }
    public var profilesDir: URL { dataDir.appendingPathComponent("profiles", isDirectory: true) }
    public func profileDir(_ id: String) -> URL { profilesDir.appendingPathComponent(id, isDirectory: true) }
    public func stateDatabase(_ id: String) -> URL { profileDir(id).appendingPathComponent("profile-state.db") }
    /// Claude config folders Orca looks in for chats to search (a JSON array of absolute paths;
    /// Orca adds the ones it sees transcripts in, newest first, up to 32).
    public var observedClaudeConfigDirs: URL { dataDir.appendingPathComponent("claude-observed-config-dirs.json") }
    public var daemonLog: URL { dataDir.appendingPathComponent("logs/daemon.log") }

    /// Which Orca profile is in use, and how that was decided.
    public struct ActiveProfile: Equatable, Sendable {
        public let id: String
        /// chosen (in Setup), activeProfileId (Orca's profile index names it), onlyProfile (the one
        /// profile folder with a state database) or none.
        public let source: String
    }

    /// The profile Orca opens: `activeProfileId` of its profile index when that profile has a
    /// state database, else the only profile folder that has one.
    public func activeProfile() -> ActiveProfile? {
        let fm = FileManager.default
        if let id = chosenProfile, Self.isProfileId(id), fm.fileExists(atPath: stateDatabase(id).path) {
            return ActiveProfile(id: id, source: "chosen")
        }
        if let data = try? Data(contentsOf: profileIndex),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let id = obj["activeProfileId"] as? String, Self.isProfileId(id),
            fm.fileExists(atPath: stateDatabase(id).path)
        {
            return ActiveProfile(id: id, source: "activeProfileId")
        }
        let ids = ((try? fm.contentsOfDirectory(atPath: profilesDir.path)) ?? [])
            .filter { Self.isProfileId($0) && fm.fileExists(atPath: stateDatabase($0).path) }
        return ids.count == 1 ? ActiveProfile(id: ids[0], source: "onlyProfile") : nil
    }

    /// A profile id that is safe as a folder name.
    static func isProfileId(_ id: String) -> Bool {
        (1...128).contains(id.count) && id != "." && id != ".."
            && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) }
    }
}
