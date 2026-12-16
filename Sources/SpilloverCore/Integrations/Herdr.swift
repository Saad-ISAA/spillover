import Foundation

/// The Herdr terminal (herdr-core) a chat runs in, as its process environment names it.
public struct HerdrTerminal: Equatable, Sendable, Codable {
    /// `HC_TERMINAL_ID`: the terminal's address, such as `t7`.
    public let id: String
    /// `HC_TERMINAL_SOCKET`: the core that terminal belongs to, when set.
    public let socket: String?

    public init(id: String, socket: String?) {
        self.id = id
        self.socket = socket
    }
}

/// The one place that talks to herdr-core, through its `hc` command. Herdr keeps terminals
/// alive and can type into them, so a chat running in one can be restarted on another account
/// and told to resume, the way an editor chat is through its panel.
///
/// Only these commands are used: `hc send <terminal> <text>` (paste and press Enter; hc waits for
/// a draft the person is typing, and refuses a program that waits on a question: Spillover never
/// forces it), `hc run --bg --cwd <folder> <program> <args>` when the chat's terminal ended with it
/// (`--` keeps claude's own options away from hc), `hc rm <terminal>` for that ended terminal, and
/// `hc get --json <terminal>`, of which only the program's status word, and for an ended chat its
/// terminal's name, labels, keep setting and claude's own options, are read. Nothing on a
/// terminal's screen is read. For Setup's Connections (read-only): `hc server status --json`
/// (its version) and `hc ls --json` (each terminal's address, name, folder, labels, status and the
/// program in front). From hc 0.1.23 `ls` leaves out most of that: the same list is then read
/// with the protocol's `terminal.list` (`hc connect`), or else with one `hc get` per terminal. Moving a chat to Orca removes its tab: `hc kill <terminal>`, then `hc rm`.
///
/// The person can choose the `hc` to use and the core's socket in Setup (`ConnectionSettings`).
public struct Herdr {
    public static let terminalKey = "HC_TERMINAL_ID"
    public static let socketKey = "HC_TERMINAL_SOCKET"
    /// Environment variables the session scanner keeps from a Claude process for this.
    public static let keptVariables: Set<String> = [terminalKey, socketKey]

    public enum Failure: Error, Equatable, LocalizedError {
        case notFound
        case launcherMissing
        /// The program in the terminal waits on a question (Claude's first-run screens, folder
        /// trust, which account to use, a permission): hc did not type into it.
        case blocked
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .notFound: return "Herdr's hc command was not found."
            case .launcherMissing: return "Connect terminals under Setup first: a restarted chat needs Spillover's claude."
            case .blocked: return "Claude is waiting for an answer in the chat."
            case .failed(let why): return "hc: \(why)"
            }
        }
    }

    private let env: SBEnvironment
    private let runner: CommandRunning

    public init(env: SBEnvironment, runner: CommandRunning = SystemCommandRunner()) {
        self.env = env
        self.runner = runner
    }

    /// The terminal named by a process environment, if it runs in one.
    public static func terminal(in environment: [String: String]) -> HerdrTerminal? {
        guard let id = environment[terminalKey], !id.isEmpty else { return nil }
        let socket = environment[socketKey].flatMap { $0.isEmpty ? nil : $0 }
        return HerdrTerminal(id: id, socket: socket)
    }

    /// `hc` on the PATH, else in `~/.local/bin` (where its installer puts it; apps started from
    /// a desktop often have a short PATH).
    public func executable() -> String? {
        let fm = FileManager.default
        if let chosen = ConnectionSettingsStore(env: env).load().herdr.hc {
            return fm.isExecutableFile(atPath: chosen) ? chosen : nil
        }
        var dirs = (env.processEnv["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs.append(env.home.appendingPathComponent(".local/bin").path)
        for dir in dirs where !dir.isEmpty {
            let path = (dir as NSString).appendingPathComponent("hc")
            if fm.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    public var isFound: Bool { executable() != nil }

    /// Herdr is used when `hc` is found and the person turned it on.
    public var isOn: Bool { AutoPolicyStore(env: env).current().herdr && isFound }

    /// Pastes `text` into the terminal and presses Enter.
    public func send(_ text: String, to terminal: HerdrTerminal) throws {
        try run(["send", terminal.id, text], socket: terminal.socket)
    }

    public enum Restart: Equatable, Sendable {
        /// Typed into the chat's own terminal, which was back at its shell.
        case sameTerminal
        /// That terminal had ended with the chat: started in a new one.
        case newTerminal
    }

    /// What the program in a terminal says it is doing (its own OSC 7501 status), as hc reports it.
    public struct Status: Equatable, Sendable {
        /// idle, working, done, blocked or error.
        public let state: String
        /// For blocked: permission, question or auth, when the program said.
        public let kind: String?

        public var isWaitingOnAQuestion: Bool { state == "blocked" }
    }

    /// The program's status in `terminal`, or nil when it has not said (or hc could not tell).
    public func status(of terminal: HerdrTerminal) -> Status? {
        guard let out = try? run(["get", "--json", terminal.id], socket: terminal.socket) else { return nil }
        return Self.parseStatus(out)
    }

    /// Pure rule (tested): `status.state` and `status.kind` of `hc get --json`; nothing else.
    static func parseStatus(_ json: String) -> Status? {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
            let status = obj["status"] as? [String: Any], let state = status["state"] as? String, !state.isEmpty
        else { return nil }
        return Status(state: state, kind: (status["kind"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    /// The `kind` of hc's error (`{"error":{"kind":"blocked",…}}` on stderr), when it printed one.
    static func errorKind(_ stderr: String) -> String? {
        guard let start = stderr.firstIndex(of: "{"),
            let obj = (try? JSONSerialization.jsonObject(with: Data(stderr[start...].utf8))) as? [String: Any],
            let error = obj["error"] as? [String: Any]
        else { return nil }
        return error["kind"] as? String
    }

    // MARK: Listing (read-only, for Setup's Connections)

    /// One terminal as `hc ls --json` / `hc get --json` show it; only these fields are read.
    public struct TerminalInfo: Equatable, Sendable, Codable {
        public let address: String
        public let name: String?
        /// The program's folder (the one in front, else the terminal's).
        public let cwd: String?
        /// running or finished.
        public let state: String?
        /// The program's own status word (idle, working, done, blocked, error).
        public let status: String?
        public let space: String?
        public let tab: String?
        /// What Herdr shows for it (`where` label), such as `App / 1 · Docs`.
        public let place: String?
        /// The program in front: its arguments and pid.
        public let argv: [String]
        public let pid: Int32?
        /// hc lists it but did not give its details: only the address, name and state are known.
        public var unread = false

        /// A Claude chat: the program in front is a claude.
        public var isClaude: Bool { argv.first.map { ($0 as NSString).lastPathComponent == "claude" } ?? false }

        /// The conversation its claude was started with (`--resume` or `--session-id`).
        public var conversationId: String? { ConversationID.of(args: argv) }

        /// A title for the chat: the tab's part of `where`, else the terminal's name, else its folder.
        public var title: String {
            if let place, let range = place.range(of: " · ") {
                let tail = String(place[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !tail.isEmpty { return tail }
            }
            if let name, !name.isEmpty { return name }
            return cwd.map { ($0 as NSString).lastPathComponent } ?? address
        }

        /// Between turns: a chat that can be ended without cutting work off.
        public var isIdle: Bool { status == "idle" || status == "done" }
    }

    /// The core's version (`hc server status --json`), or a failure saying why it is not reachable.
    public func serverVersion() throws -> String {
        let out = try run(["server", "status", "--json"], socket: nil)
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any] else {
            throw Failure.failed("hc server status did not answer in JSON")
        }
        return obj["version"] as? String ?? "unknown"
    }

    /// Live terminals: `hc ls --json`, and their details when that leaves them out.
    public func terminals() throws -> [TerminalInfo] {
        guard let rows = Self.rows(try run(["ls", "--json"], socket: nil)) else { throw Failure.failed("hc ls did not answer with a list") }
        if rows.allSatisfy(Self.isFull) { return rows.compactMap(Self.terminalInfo) }
        // One call for all of them, when this hc has it.
        if let answer = try? call(["connect"], socket: nil, stdin: Data(Self.listRequest.utf8), timeout: 10), answer.succeeded,
            let full = Self.listAnswer(answer.stdout), full.allSatisfy(Self.isFull)
        {
            return full.compactMap(Self.terminalInfo)
        }
        let deadline = Date().addingTimeInterval(Self.detailsTime)
        return rows.compactMap { Self.isFull($0) ? Self.terminalInfo($0) : details(of: $0, before: deadline) }
    }

    /// The longest that reading terminals one by one may take; the ones left are then unread.
    static let detailsTime: TimeInterval = 10

    /// A short row completed with `hc get`: nil when the terminal has ended since it was listed,
    /// and unread (with no folder or space) when hc does not say.
    private func details(of row: [String: Any], before deadline: Date) -> TerminalInfo? {
        guard let short = Self.terminalInfo(row) else { return nil }
        let unread = TerminalInfo(
            address: short.address, name: short.name, cwd: nil, state: short.state, status: nil, space: nil, tab: nil,
            place: nil, argv: [], pid: nil, unread: true)
        let left = deadline.timeIntervalSinceNow
        guard left > 0 else { return unread }
        guard let result = try? call(["get", "--json", short.address], socket: nil, timeout: left) else { return unread }
        if !result.succeeded { return Self.errorKind(result.stderr) == "not_found" ? nil : unread }
        guard let full = (try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8))) as? [String: Any], Self.isFull(full),
            let info = Self.terminalInfo(full)
        else { return unread }
        return info.state == "finished" ? nil : info
    }

    /// One terminal (`hc get --json`), or nil when hc does not know it.
    public func info(of terminal: HerdrTerminal) -> TerminalInfo? {
        guard let out = try? run(["get", "--json", terminal.id], socket: terminal.socket),
            let obj = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any]
        else { return nil }
        return Self.terminalInfo(obj)
    }

    /// Ends the program in `terminal` and removes it, with its tab. hc refuses to remove a live
    /// terminal, so a failed `kill` (its program had already ended) is not an error. A terminal
    /// that is already gone (one started for claude alone ends with it) counts as removed.
    public func remove(_ terminal: HerdrTerminal) throws {
        _ = try? run(["kill", terminal.id], socket: terminal.socket)
        do {
            try run(["rm", terminal.id], socket: terminal.socket)
        } catch Failure.failed where info(of: terminal) == nil {
            return
        }
    }

    /// What a terminal running a chat is, to put the chat back as it was: its name, labels, keep
    /// setting and claude's options. Nil when hc does not know the terminal.
    public func snapshot(of terminal: HerdrTerminal) -> Snapshot? {
        guard let out = try? run(["get", "--json", terminal.id], socket: terminal.socket) else { return nil }
        return Self.parseSnapshot(out)
    }

    /// Pure rule (tested): `terminals` of `hc ls --json` (or a bare list); nil when it
    /// is neither.
    static func parseTerminals(_ json: String) -> [TerminalInfo]? { rows(json)?.compactMap(terminalInfo) }

    private static func rows(_ json: String) -> [[String: Any]]? {
        let any = try? JSONSerialization.jsonObject(with: Data(json.utf8))
        return (any as? [String: Any])?["terminals"] as? [[String: Any]] ?? any as? [[String: Any]]
    }

    /// Whether hc gave a terminal's details, not only the short row of `ls` since 0.1.23.
    private static func isFull(_ t: [String: Any]) -> Bool { t["labels"] != nil || t["argv"] != nil || t["foreground"] != nil }

    /// The protocol's read-only list of live terminals (`hc schema`), one JSON message per line.
    static let listRequest = #"{"jsonrpc":"2.0","id":1,"method":"terminal.list","params":{}}"# + "\n"

    private static func listAnswer(_ out: String) -> [[String: Any]]? {
        for line in out.split(separator: "\n") {
            let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
            if let list = (message?["result"] as? [String: Any])?["terminals"] as? [[String: Any]] { return list }
        }
        return nil
    }

    static func terminalInfo(_ t: [String: Any]) -> TerminalInfo? {
        guard let address = t["address"] as? String ?? t["id"] as? String, !address.isEmpty else { return nil }
        let labels = t["labels"] as? [String: Any] ?? [:]
        let front = t["foreground"] as? [String: Any] ?? [:]
        let argv = (front["argv"] as? [String]) ?? (t["argv"] as? [String]) ?? []
        let status = (t["status"] as? [String: Any])?["state"] as? String
        let nonEmpty = { (v: Any?) -> String? in (v as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return TerminalInfo(
            address: address, name: nonEmpty(t["name"]), cwd: nonEmpty(front["cwd"]) ?? nonEmpty(t["cwd"]),
            state: nonEmpty(t["state"]), status: status, space: nonEmpty(labels["herdr.space"]),
            tab: nonEmpty(labels["herdr.tab"]), place: nonEmpty(labels["where"]), argv: argv,
            pid: (front["pid"] as? NSNumber).map { Int32(truncating: $0) })
    }

    /// Starts the conversation again, through Spillover's claude so it runs on the folder's
    /// account with its history: typed into `terminal` when its shell is back, else in a new
    /// Herdr terminal in `cwd`.
    ///
    /// `keeping`: what the terminal was before the chat ended (taken while it ran), restored when
    /// the terminal is gone and its options passed either way. `prompt`: a first message for the
    /// resumed chat.
    @discardableResult
    public func restart(
        conversationId: String, cwd: String, in terminal: HerdrTerminal, keeping snapshot: Snapshot? = nil, prompt: String? = nil
    ) throws -> Restart {
        guard let id = ConversationID.valid(conversationId) else { throw Failure.failed("not a conversation id") }
        let claude = env.paths.shimsDir.appendingPathComponent("claude").path
        guard FileManager.default.isExecutableFile(atPath: claude) else { throw Failure.launcherMissing }
        if let line = Self.restartLine(
            claude: claude, cwd: cwd, conversationId: id, options: snapshot?.claudeOptions ?? [], prompt: prompt)
        {
            do {
                try run(["send", terminal.id, line], socket: terminal.socket)
                return .sameTerminal
            } catch Failure.failed {
                // Its terminal ended with the chat: a new one below.
            }
        }
        // The new terminal takes the ended one's place: its name, its labels (which space and tab a
        // Herdr window shows it in), its keep setting and claude's options (such as the permission
        // mode). The ended terminal is removed after the new one starts: a Herdr window drops a
        // space that is left empty, and with it the name the person gave that space. A finished
        // terminal does not hold its name, so the new one can take it while the old one is there.
        let ended = (try? run(["get", "--json", terminal.id], socket: terminal.socket)).flatMap(Self.parseEnded)
        defer { if ended != nil { _ = try? run(["rm", terminal.id], socket: terminal.socket) } }
        // A snapshot taken while the chat ran knows more than the ended terminal (which may be gone).
        let replacing = snapshot ?? ended
        do {
            try run(
                Self.runArguments(claude: claude, cwd: cwd, conversationId: id, replacing: replacing, prompt: prompt),
                socket: terminal.socket)
        } catch Failure.failed where replacing?.name != nil {
            // Another live terminal took the name meanwhile: the chat matters more than its name.
            var unnamed = replacing
            unnamed?.name = nil
            try run(
                Self.runArguments(claude: claude, cwd: cwd, conversationId: id, replacing: unnamed, prompt: prompt),
                socket: terminal.socket)
        }
        return .newTerminal
    }

    /// What a new terminal keeps from the chat's ended one (or from a snapshot of it).
    public struct Snapshot: Equatable, Sendable, Codable {
        public var name: String?
        /// Without `where`, which Herdr sets itself once it places a terminal.
        public var labels: [String: String]
        public var keep: Bool
        /// Claude's own options from the command line that a restart keeps.
        public var claudeOptions: [String]

        public init(name: String?, labels: [String: String], keep: Bool, claudeOptions: [String]) {
            self.name = name
            self.labels = labels
            self.keep = keep
            self.claudeOptions = claudeOptions
        }
    }

    typealias EndedTerminal = Snapshot

    /// Options that change how a chat behaves and are kept across a restart, and whether each
    /// takes a value.
    static let keptOptions: [String: Bool] = ["--permission-mode": true, "--model": true, "--dangerously-skip-permissions": false]

    /// Pure rule (tested): the ended terminal in `hc get --json`, or nil when it is not finished
    /// (a live terminal is never replaced) or hc said nothing usable.
    static func parseEnded(_ json: String) -> EndedTerminal? {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
            obj["state"] as? String == "finished"
        else { return nil }
        return snapshot(obj)
    }

    /// Pure rule (tested): a live or ended terminal in `hc get --json`; claude's options come from
    /// the program in front (a chat typed into a shell), else from the terminal's own command.
    static func parseSnapshot(_ json: String) -> Snapshot? {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return nil }
        return snapshot(obj)
    }

    private static func snapshot(_ obj: [String: Any]) -> Snapshot {
        let name = (obj["name"] as? String).flatMap { isTerminalName($0) ? $0 : nil }
        var labels: [String: String] = [:]
        for (key, value) in (obj["labels"] as? [String: Any]) ?? [:] {
            guard key != "where", let text = value as? String, isLabel(key, text) else { continue }
            labels[key] = text
        }
        let front = ((obj["foreground"] as? [String: Any])?["argv"] as? [String]).flatMap { $0.isEmpty ? nil : $0 }
        let argv = front ?? (obj["argv"] as? [String]) ?? []
        return Snapshot(name: name, labels: labels, keep: obj["keep"] as? Bool ?? false, claudeOptions: claudeOptions(in: argv))
    }

    /// Kept options in a command line, in order, as `--option value` (also read as `--option=value`).
    static func claudeOptions(in argv: [String]) -> [String] {
        var kept: [String] = []
        var i = 0
        while i < argv.count {
            let arg = argv[i]
            let parts = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if let takesValue = keptOptions[parts[0]] {
                if !takesValue {
                    if parts.count == 1 { kept.append(arg) }
                } else if parts.count == 2 {
                    if isOptionValue(parts[1]) { kept += [parts[0], parts[1]] }
                } else if i + 1 < argv.count {
                    if isOptionValue(argv[i + 1]) { kept += [arg, argv[i + 1]] }
                    i += 1
                }
            }
            i += 1
        }
        return kept
    }

    /// Pure rule (tested): `hc run` arguments that start the conversation in a new terminal.
    static func runArguments(
        claude: String, cwd: String, conversationId: String, replacing ended: EndedTerminal?, prompt: String? = nil
    ) -> [String] {
        var args = ["run", "--bg", "--no-parent", "--cwd", cwd]
        if let ended {
            if let name = ended.name { args += ["--name", name] }
            for (key, value) in ended.labels.sorted(by: { $0.key < $1.key }) { args += ["--label", "\(key)=\(value)"] }
            if ended.keep { args.append("--keep") }
        }
        return args + ["--", claude] + (ended?.claudeOptions ?? []) + ["--resume", conversationId] + (prompt.map { [$0] } ?? [])
    }

    /// hc's own rule for names: 1-32 of a-z 0-9 - _.
    static func isTerminalName(_ name: String) -> Bool {
        (1...32).contains(name.unicodeScalars.count)
            && name.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" }
    }

    static func isLabel(_ key: String, _ value: String) -> Bool {
        !key.isEmpty && key.count <= 64 && value.count <= 256 && !key.contains("=")
            && !(key + value).unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func isOptionValue(_ value: String) -> Bool {
        (1...64).contains(value.unicodeScalars.count) && !value.hasPrefix("-")
            && value.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "._:-[]".unicodeScalars.contains($0) }
    }

    /// The shell line that continues a conversation in its folder: `cd -- '<folder>' && '<claude>'
    /// --resume <id>`, or nil when a path holds anything a shell could read differently. The line
    /// is typed into whatever shell the terminal runs (POSIX or fish), so only paths that mean
    /// the same inside single quotes in all of them are typed: no quote, no backslash (fish reads
    /// `\\` and `\'` there), no newline or other control character (a newline would end the line
    /// early). Other paths go through `hc run --cwd`, which passes them as arguments.
    /// `options` are claude's kept options (their values are letters, digits and `._:-[]`, quoted
    /// so a shell never globs `[]`); `prompt`, a first message, is typed only when plain too.
    public static func restartLine(
        claude: String, cwd: String, conversationId: String, options: [String] = [], prompt: String? = nil
    ) -> String? {
        guard ConversationID.valid(conversationId) != nil, isPlain(cwd), isPlain(claude), prompt.map(isPlain) ?? true,
            options.allSatisfy({ $0.hasPrefix("--") || isOptionValue($0) })
        else { return nil }
        let quoted = options.map { $0.hasPrefix("-") ? " \($0)" : " '\($0)'" }.joined()
        return "cd -- '\(cwd)' && '\(claude)'\(quoted) --resume \(conversationId)\(prompt.map { " '\($0)'" } ?? "")"
    }

    static func isPlain(_ path: String) -> Bool {
        !path.isEmpty && !path.unicodeScalars.contains {
            $0 == "'" || $0 == "\\" || CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .lineSeparator
                || $0.properties.generalCategory == .paragraphSeparator
        }
    }

    @discardableResult
    private func run(_ args: [String], socket: String?) throws -> String {
        let result = try call(args, socket: socket)
        guard result.succeeded else {
            if Self.errorKind(result.stderr) == "blocked" { throw Failure.blocked }
            let why = (result.stderr.isEmpty ? result.stdout : result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure.failed(result.timedOut ? "timed out" : Redaction.scrub(why.isEmpty ? "exit \(result.status)" : why))
        }
        return result.stdout
    }

    private func call(_ args: [String], socket: String?, stdin: Data? = nil, timeout: TimeInterval = 30) throws -> CommandResult {
        guard let hc = executable() else { throw Failure.notFound }
        var environment = env.processEnv
        // Talk to the core the chat's terminal belongs to, as an outside caller (never as that
        // terminal itself).
        environment.removeValue(forKey: Self.terminalKey)
        if let socket = socket ?? ConnectionSettingsStore(env: env).load().herdr.socket {
            environment[Self.socketKey] = socket
        } else {
            environment.removeValue(forKey: Self.socketKey)
        }
        return runner.run(hc, args, env: environment, timeout: timeout, stdin: stdin, directory: nil)
    }
}
