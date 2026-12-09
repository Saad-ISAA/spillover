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
/// Only three commands are used: `hc send <terminal> <text>` (paste and press Enter; hc waits for
/// a draft the person is typing), and `hc run --bg --cwd <folder> <program> <args>` when the
/// chat's terminal ended with it (`--` keeps claude's own options away from hc). Nothing is read from a terminal.
public struct Herdr {
    public static let terminalKey = "HC_TERMINAL_ID"
    public static let socketKey = "HC_TERMINAL_SOCKET"
    /// Environment variables the session scanner keeps from a Claude process for this.
    public static let keptVariables: Set<String> = [terminalKey, socketKey]

    public enum Failure: Error, Equatable, LocalizedError {
        case notFound
        case launcherMissing
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .notFound: return "Herdr's hc command was not found."
            case .launcherMissing: return "Connect terminals under Setup first: a restarted chat needs Spillover's claude."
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

    /// Starts the conversation again, through Spillover's claude so it runs on the folder's
    /// account with its history: typed into `terminal` when its shell is back, else in a new
    /// Herdr terminal in `cwd`.
    @discardableResult
    public func restart(conversationId: String, cwd: String, in terminal: HerdrTerminal) throws -> Restart {
        guard let id = ConversationID.valid(conversationId) else { throw Failure.failed("not a conversation id") }
        let claude = env.paths.shimsDir.appendingPathComponent("claude").path
        guard FileManager.default.isExecutableFile(atPath: claude) else { throw Failure.launcherMissing }
        if let line = Self.restartLine(claude: claude, cwd: cwd, conversationId: id) {
            do {
                try run(["send", terminal.id, line], socket: terminal.socket)
                return .sameTerminal
            } catch Failure.failed {
                // Its terminal ended with the chat: a new one below.
            }
        }
        try run(["run", "--bg", "--no-parent", "--cwd", cwd, "--", claude, "--resume", id], socket: terminal.socket)
        return .newTerminal
    }

    /// The shell line that continues a conversation in its folder: `cd -- '<folder>' && '<claude>'
    /// --resume <id>`, or nil when a path holds anything a shell could read differently. The line
    /// is typed into whatever shell the terminal runs (POSIX or fish), so only paths that mean
    /// the same inside single quotes in all of them are typed: no quote, no backslash (fish reads
    /// `\\` and `\'` there), no newline or other control character (a newline would end the line
    /// early). Other paths go through `hc run --cwd`, which passes them as arguments.
    public static func restartLine(claude: String, cwd: String, conversationId: String) -> String? {
        guard ConversationID.valid(conversationId) != nil, isPlain(cwd), isPlain(claude) else { return nil }
        return "cd -- '\(cwd)' && '\(claude)' --resume \(conversationId)"
    }

    static func isPlain(_ path: String) -> Bool {
        !path.isEmpty && !path.unicodeScalars.contains {
            $0 == "'" || $0 == "\\" || CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .lineSeparator
                || $0.properties.generalCategory == .paragraphSeparator
        }
    }

    private func run(_ args: [String], socket: String?) throws {
        guard let hc = executable() else { throw Failure.notFound }
        var environment = env.processEnv
        // Talk to the core the chat's terminal belongs to, as an outside caller (never as that
        // terminal itself).
        environment.removeValue(forKey: Self.terminalKey)
        if let socket { environment[Self.socketKey] = socket } else { environment.removeValue(forKey: Self.socketKey) }
        let result = runner.run(hc, args, env: environment, timeout: 30)
        guard result.succeeded else {
            let why = (result.stderr.isEmpty ? result.stdout : result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure.failed(result.timedOut ? "timed out" : Redaction.scrub(why.isEmpty ? "exit \(result.status)" : why))
        }
    }
}
