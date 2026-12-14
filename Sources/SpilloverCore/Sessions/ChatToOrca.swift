import Foundation

/// One chat moved (or tried) from a Herdr terminal into Orca: enough to move it back.
public struct ConnectionMoveRecord: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// Under way (a record left like this means Spillover stopped in the middle).
        case started
        case moved
        /// Something failed and the chat was put back in its Herdr terminal.
        case rolledBack
        /// Something failed and the chat could not be put back by itself: see `reason`.
        case failed
    }

    public let id: String
    public let conversationId: String
    public let folder: String
    /// The Herdr terminal it ran in, the core's socket, and where Herdr showed it.
    public let herdrTerminal: String
    public let herdrSocket: String?
    public let space: String?
    public let tab: String?
    public let title: String
    /// claude's own options it ran with (such as its permission mode), kept for the way back.
    public let claudeOptions: [String]
    /// The account its folder routes to (the one it continues on).
    public var account: String?
    public var orcaWorkspace: String?
    public var orcaTerminal: String?
    /// It was working or waiting when it was moved (--force).
    public let forced: Bool
    public var status: Status
    public var reason: String?
    public let startedAt: Date
    public var finishedAt: Date?
}

/// The only reader and writer of `connection-moves.json`.
public struct ConnectionMoveStore {
    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    public var file: URL { env.paths.root.appendingPathComponent("connection-moves.json") }

    /// Every move, oldest first.
    public func all() -> [ConnectionMoveRecord] {
        guard SafeFS.trustProblem(file, name: "connection-moves.json") == nil, let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ConnectionMoveRecord].self, from: data)) ?? []
    }

    /// Adds `record`, or replaces the one with its id.
    public func save(_ record: ConnectionMoveRecord) throws {
        try SafeFS.ensureDir(env.paths.root)
        try SafeFS.withLock(root: env.paths.root) {
            var list = all()
            if let i = list.firstIndex(where: { $0.id == record.id }) { list[i] = record } else { list.append(record) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try SafeFS.writeAtomic(try encoder.encode(list), to: file)
        }
    }
}

/// What Claude shows on its way into a resumed chat, and the answer Spillover gives (the same
/// answers a person moving the chat by hand gives). Pure, tested.
public enum ClaudeScreenAnswers {
    public enum Key: Equatable, Sendable {
        case down, up, enter, escape
    }

    /// How many of the screen's last non-empty lines a question must be in: a dialog Claude shows
    /// now sits at the bottom, while text further up (the conversation, a quoted prompt) is never
    /// answered.
    static let dialogLines = 12

    /// The bottom of `screen`, where a dialog showing now is.
    static func bottom(_ screen: String) -> String {
        screen.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .suffix(dialogLines).joined(separator: "\n")
    }

    /// The keys to press for the question at the bottom of `screen`, or nil when none of these is
    /// showing. Only questions a move answers for the person are answered yes: continuing the
    /// conversation on the folder's account (already decided by moving it) and trusting the folder
    /// it already ran in. Anything that would install or change something is declined.
    public static func answer(_ screen: String) -> [Key]? {
        let screen = bottom(screen)
        // "This session belongs to another account": choose "Copy to … and continue".
        if screen.contains("belongs to another account"), screen.contains("Copy to") { return [.down, .down, .enter] }
        // The organization follow-up: "Copy this session to …", confirm rather than go back.
        if screen.contains("Copy this session to"), screen.contains("Go Back") { return [.up, .enter] }
        if screen.contains("Make auto mode your default?") { return [.down, .enter] }
        // Never install a plugin on the person's behalf: decline it (they can install it later).
        if screen.contains("Install this LSP plugin?") { return [.escape] }
        if screen.contains("trust the files in this folder") || screen.contains("Do you trust") { return [.enter] }
        return nil
    }

    /// Claude's prompt is up and waits for a message: its mode line shows, and no question does.
    public static func isReady(_ screen: String) -> Bool {
        let screen = bottom(screen)
        guard answer(screen) == nil, !screen.lowercased().contains("enter to confirm") else { return false }
        let lower = screen.lowercased()
        return readyMarks.contains { lower.contains($0) }
    }

    static let readyMarks = [
        "? for shortcuts", "bypass permissions on", "accept edits on", "plan mode on", "auto mode on", "shift+tab to cycle",
    ]

    /// The escape sequence a terminal sends for a key (Enter is sent on its own).
    static func sequence(_ key: Key) -> String? {
        switch key {
        case .down: return "\u{1B}[B"
        case .up: return "\u{1B}[A"
        case .escape: return "\u{1B}"
        case .enter: return nil
        }
    }
}

/// Moves a Claude chat from its Herdr terminal into an Orca terminal in the same folder (that
/// folder's Orca workspace), on the account the folder routes to, with the same conversation.
/// Only an idle chat moves unless forced. Every step that fails puts the chat back: its Herdr
/// terminal is kept until the chat runs in Orca, and a chat already ended is resumed there again.
/// Each move is recorded in `connection-moves.json`.
///
/// Herdr is reached only through `Herdr`, Orca only through `Orca`; the chat's process is ended
/// with `ChatMover.end` and its conversation readied for the account with `ConversationStore`
/// and `MoveConsents`, as any other move.
public struct ChatToOrca {
    public enum Failure: Error, Equatable, LocalizedError {
        /// The chat is working or waiting for an answer: move it with force, or when it is idle.
        case busy(String)
        /// Nothing was changed: the reason says why.
        case refused(String)

        public var errorDescription: String? {
            switch self {
            case .busy(let state):
                return "The chat is \(state); only idle chats move. Wait for it, or move it anyway with --force."
            case .refused(let why): return why
            }
        }
    }

    /// What the move does outside Spillover, so tests can stand in for running chats.
    public struct Hooks {
        public var sessions: () -> [RunningSession]
        public var end: (RunningSession) throws -> Bool
        public var sleep: (TimeInterval) -> Void
        public var now: () -> Date

        public init(
            sessions: @escaping () -> [RunningSession], end: @escaping (RunningSession) throws -> Bool,
            sleep: @escaping (TimeInterval) -> Void, now: @escaping () -> Date = Date.init
        ) {
            self.sessions = sessions
            self.end = end
            self.sleep = sleep
            self.now = now
        }

        public static func live(env: SBEnvironment) -> Hooks {
            Hooks(
                sessions: { SessionScanner(env: env).scan() }, end: { try ChatMover.end($0) },
                sleep: { Thread.sleep(forTimeInterval: $0) })
        }
    }

    static let continueMessage =
        "Spillover moved this chat from Herdr to Orca in the middle of your turn; the conversation and folder are the same. Carry on from where you stopped."

    private let env: SBEnvironment
    private let herdr: Herdr
    private let orca: Orca
    private let hooks: Hooks
    private let store: ConnectionMoveStore
    /// How many screens to look at (one every `poll` seconds) before giving up on Claude's prompt.
    private let attempts: Int
    private let poll: TimeInterval

    public init(
        env: SBEnvironment, runner: CommandRunning = SystemCommandRunner(), hooks: Hooks? = nil, attempts: Int = 45,
        poll: TimeInterval = 2
    ) {
        self.env = env
        self.herdr = Herdr(env: env, runner: runner)
        self.orca = Orca(env: env, runner: runner)
        self.hooks = hooks ?? .live(env: env)
        self.store = ConnectionMoveStore(env: env)
        self.attempts = attempts
        self.poll = poll
    }

    /// Moves the chat in Herdr terminal `address`. Throws `Failure` when nothing was changed;
    /// otherwise returns the record, whose status says whether it moved or was put back.
    public func move(terminal address: String, force: Bool) throws -> ConnectionMoveRecord {
        // Checks first: nothing is touched until every one passes.
        guard orca.isFound else { throw Failure.refused("Orca's orca-ide command was not found.") }
        guard orca.serves() else { throw Failure.refused("Orca's runtime is not reachable: start Orca first.") }
        let shim = env.paths.shimsDir.appendingPathComponent("claude").path
        guard FileManager.default.isExecutableFile(atPath: shim) else { throw Failure.refused(Herdr.Failure.launcherMissing.localizedDescription) }
        guard herdr.isFound else { throw Failure.refused(Herdr.Failure.notFound.localizedDescription) }
        guard let info = herdr.info(of: HerdrTerminal(id: address, socket: nil)) else {
            throw Failure.refused("Herdr has no terminal \(address).")
        }
        guard info.isClaude else { throw Failure.refused("Terminal \(address) is not running a Claude chat.") }
        if !info.isIdle, !force { throw Failure.busy(info.status ?? "busy") }
        guard let session = hooks.sessions().first(where: { $0.herdr?.id == address || (info.pid != nil && $0.pid == info.pid) }) else {
            throw Failure.refused("No Claude process was found for terminal \(address).")
        }
        let terminal = HerdrTerminal(id: address, socket: session.herdr?.socket)
        guard let conversation = session.conversationId ?? info.conversationId else {
            throw Failure.refused("The chat in \(address) has no conversation id to resume.")
        }
        guard let folder = session.cwd ?? info.cwd else { throw Failure.refused("The chat's folder is not known.") }
        let options = Herdr.claudeOptions(in: info.argv)
        guard let command = Self.command(claude: shim, cwd: folder, conversationId: conversation, options: options) else {
            throw Failure.refused("The chat's folder holds characters Spillover does not type into a shell.")
        }
        let workspace = Self.workspace(for: folder, in: (try? orca.workspaces()) ?? [])
        let account = try readyAccount(conversation: conversation, folder: folder, holder: session.spilloverProfile)

        var record = ConnectionMoveRecord(
            id: UUID().uuidString.lowercased(), conversationId: conversation, folder: folder, herdrTerminal: address,
            herdrSocket: terminal.socket, space: info.space, tab: info.tab, title: info.title, claudeOptions: options,
            account: account, orcaWorkspace: workspace, orcaTerminal: nil, forced: !info.isIdle, status: .started, reason: nil,
            startedAt: hooks.now(), finishedAt: nil)
        try store.save(record)

        // 1. End the chat in Herdr. If it does not stop, nothing else is done.
        let stopped: Bool
        do { stopped = try hooks.end(session) } catch { stopped = SessionControl.isGone(session) }
        guard stopped else {
            return try finish(&record, .failed, "Claude did not stop; its Herdr terminal was left as it is.")
        }

        // 2. Resume it in Orca, in the folder's workspace.
        let handle: String
        do {
            handle = try orca.createTerminal(in: workspace, title: info.title, command: command)
        } catch {
            return try rollBack(&record, terminal: terminal, why: "Orca did not open a terminal (\(error.localizedDescription))")
        }
        record.orcaTerminal = handle
        try store.save(record)

        // 3. Answer Claude's questions on the way in, until its prompt waits for a message.
        var resumed: RunningSession?
        var ready = false
        for _ in 0..<attempts {
            hooks.sleep(poll)
            let screen = ((try? orca.readTerminal(handle)) ?? []).suffix(25).joined(separator: "\n")
            if let keys = ClaudeScreenAnswers.answer(screen) {
                press(keys, in: handle)
                continue
            }
            resumed = resumed ?? hooks.sessions().first { $0.conversationId == conversation && $0.pid != session.pid }
            if ClaudeScreenAnswers.isReady(screen), resumed != nil {
                ready = true
                break
            }
        }
        guard ready else {
            return try rollBack(
                &record, terminal: terminal, closing: handle, resumed: resumed,
                why: "Claude did not get ready in Orca\(resumed == nil ? " (its process was not found)" : "")")
        }
        if record.forced {
            hooks.sleep(2)
            try? orca.sendToTerminal(handle, text: Self.continueMessage, enter: true)
        }

        // 4. Remove its Herdr terminal, with its tab.
        do {
            try herdr.remove(terminal)
        } catch {
            return try rollBack(
                &record, terminal: terminal, closing: handle, resumed: resumed,
                why: "Herdr did not remove the old tab (\(error.localizedDescription))")
        }
        return try finish(&record, .moved, nil)
    }

    /// The account the chat continues on: its folder's, as the Resolver decides. Its conversation
    /// is copied there when it is on another account, and Claude's account question is answered
    /// for this move, as for any move Spillover makes.
    private func readyAccount(conversation: String, folder: String, holder: String?) throws -> String? {
        switch Resolver(env: env).resolve(cwd: folder, preferring: holder, record: false) {
        case .unrouted:
            return nil
        case .refused(let refusal):
            throw Failure.refused(refusal.message)
        case .routed(let profile, _):
            let profiles = (try? ProfileStore(env: env).all()) ?? []
            do {
                try ConversationStore(env: env).ensure(id: conversation, cwd: folder, target: profile, among: profiles)
                try MoveConsents(env: env).grant(conversation, to: profile.id)
            } catch {
                throw Failure.refused("The conversation could not be readied for \(profile.displayName): \(error.localizedDescription)")
            }
            return profile.id
        }
    }

    private func press(_ keys: [ClaudeScreenAnswers.Key], in handle: String) {
        for key in keys {
            if let text = ClaudeScreenAnswers.sequence(key) {
                try? orca.sendToTerminal(handle, text: text, enter: false)
            } else {
                try? orca.sendToTerminal(handle, text: nil, enter: true)
            }
            hooks.sleep(1)
        }
    }

    /// Puts the chat back in its Herdr terminal: ends it in Orca (when it got that far), closes
    /// the Orca terminal and resumes the conversation in Herdr.
    private func rollBack(
        _ record: inout ConnectionMoveRecord, terminal: HerdrTerminal, closing handle: String? = nil,
        resumed: RunningSession? = nil, why: String
    ) throws -> ConnectionMoveRecord {
        let running = resumed ?? hooks.sessions().first { $0.conversationId == record.conversationId }
        if let running { _ = try? hooks.end(running) }
        if let handle { try? orca.closeTerminal(handle) }
        do {
            try herdr.restart(conversationId: record.conversationId, cwd: record.folder, in: terminal)
            return try finish(&record, .rolledBack, why + "; the chat was resumed in its Herdr terminal.")
        } catch {
            return try finish(
                &record, .failed,
                why + "; resuming it in Herdr failed too (\(error.localizedDescription)). Resume it by hand: claude --resume \(record.conversationId) in \(record.folder)")
        }
    }

    private func finish(_ record: inout ConnectionMoveRecord, _ status: ConnectionMoveRecord.Status, _ reason: String?) throws
        -> ConnectionMoveRecord
    {
        record.status = status
        record.reason = reason
        record.finishedAt = hooks.now()
        try store.save(record)
        return record
    }

    // MARK: Pure rules (tested)

    /// The line Orca's terminal runs: into the folder, then Spillover's claude resuming the
    /// conversation with the options it ran with. Nil when a path is not plain enough to type.
    static func command(claude: String, cwd: String, conversationId: String, options: [String]) -> String? {
        guard let line = Herdr.restartLine(claude: claude, cwd: cwd, conversationId: conversationId) else { return nil }
        // Option values are letters, digits and ._:-[] only; quoted so a shell never globs [].
        return ([line] + options.map { $0.hasPrefix("-") ? $0 : "'\($0)'" }).joined(separator: " ")
    }

    /// Orca's workspace for a folder: the one at that folder, else the deepest one holding it,
    /// else the folder itself.
    static func workspace(for folder: String, in workspaces: [Orca.Workspace]) -> String {
        if let exact = workspaces.first(where: { $0.path == folder }) { return exact.selector }
        let holding = workspaces.filter { folder.hasPrefix($0.path.hasSuffix("/") ? $0.path : $0.path + "/") }
        if let deepest = holding.max(by: { $0.path.count < $1.path.count }) { return deepest.selector }
        return "path:\(folder)"
    }
}
