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
    /// Its Herdr terminal as it was before the move (name, labels, keep setting, options).
    public let herdrSnapshot: Herdr.Snapshot?
    /// The account its folder routes to (the one it continues on).
    public var account: String?
    public var orcaWorkspace: String?
    public var orcaTerminal: String?
    /// It was working or waiting when it was moved (--force).
    public let forced: Bool
    public var status: Status
    public var reason: String?
    /// Moved, with something left over (such as the Herdr tab, when hc did not remove it).
    public var warning: String?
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

    /// Marks moves left `started` by a Spillover that stopped in the middle (its lock is gone) as
    /// failed, saying how to pick the chat up. Returns how many there were.
    @discardableResult
    public func settle(now: Date = Date()) -> Int {
        let stale = all().filter { $0.status == .started && !ChatMover.isMoving($0.conversationId, env: env) }
        for var record in stale {
            record.status = .failed
            record.reason = "Spillover stopped in the middle of this move. If the chat runs in neither Herdr nor Orca, "
                + "resume it with claude --resume \(record.conversationId) in \(record.folder)."
            record.finishedAt = now
            try? save(record)
        }
        return stale.count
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

/// What Claude's screen shows while a resumed chat starts in Orca: its prompt (the mode line under
/// the input box), a dialog (numbered options with the selection marker, in one block at the
/// bottom), or neither yet. Text in the conversation above is never read as a dialog. Pure, tested.
public enum ClaudeScreen {
    public enum Dialog: Equatable, Sendable {
        /// "Install this LSP plugin?": declined.
        case lspPlugin
        /// "Make auto mode your default?": declined.
        case autoModeDefault
        /// Folder trust: the move is put back (trust is carried over before a move; asked anyway,
        /// it is the person's to answer).
        case folderTrust
        /// Which account to continue on: the move is put back (the move consent turns this off; shown
        /// anyway, the account would be the person's choice).
        case accountChoice
        /// Anything else: the move is put back, saying what was asked.
        case other(String)

        /// Dialogs answered no, with Escape.
        public var isDeclined: Bool { self == .lspPlugin || self == .autoModeDefault }
    }

    public enum Reading: Equatable, Sendable {
        case ready
        case dialog(Dialog)
        case waiting
    }

    static let readyMarks = [
        "? for shortcuts", "bypass permissions on", "accept edits on", "plan mode on", "auto mode on", "shift+tab to cycle",
    ]

    public static func read(_ screen: [String]) -> Reading {
        let lines = screen.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(24).map { $0 }
        guard !lines.isEmpty else { return .waiting }
        if lines.suffix(3).contains(where: { line in readyMarks.contains { line.lowercased().contains($0) } }) { return .ready }
        guard let dialog = dialog(lines) else { return .waiting }
        return .dialog(dialog)
    }

    /// The numbered option a line shows (`❯ 1. Yes`, `  2. No`, inside a box or not), and whether
    /// it is the selected one.
    static func option(_ line: String) -> (number: Int, selected: Bool)? {
        var rest = Substring(line).drop { "│|╎┃ ".contains($0) }
        var selected = false
        if let first = rest.first, "❯›>".contains(first) {
            selected = true
            rest = rest.dropFirst().drop { $0 == " " }
        }
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 2, let n = Int(digits) else { return nil }
        let after = rest.dropFirst(digits.count)
        guard after.hasPrefix(". "), after.dropFirst(2).contains(where: { !$0.isWhitespace }) else { return nil }
        return (n, selected)
    }

    static func dialog(_ lines: [String]) -> Dialog? {
        // The last option must be at the bottom (a footer line or two may follow).
        guard let last = lines.indices.last(where: { option(lines[$0]) != nil }), lines.count - 1 - last <= 3 else { return nil }
        // Walk up the block: options, with at most one wrapped line between two of them.
        var first = last
        var i = last - 1
        while i >= 0 {
            if option(lines[i]) != nil {
                first = i
            } else if i - 1 >= 0, option(lines[i - 1]) != nil, first == i + 1 {
                // a wrapped description line between two options
            } else {
                break
            }
            i -= 1
        }
        let options = lines[first...last].compactMap(option)
        guard options.count >= 2, options.map(\.number) == Array(1...options.count), options.contains(where: \.selected) else {
            return nil
        }
        let question = lines[max(0, first - 6)..<first].joined(separator: "\n")
        if question.contains("LSP plugin") { return .lspPlugin }
        if question.contains("auto mode your default") { return .autoModeDefault }
        if question.contains("trust the files") || question.contains("Do you trust") { return .folderTrust }
        if question.contains("another account") || question.contains("Copy this session") || question.contains("Copy to") {
            return .accountChoice
        }
        let asked = lines[max(0, first - 1)]
        return .other(String(asked.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init).prefix(120)))
    }
}

/// Moves a Claude chat from its Herdr terminal into an Orca terminal in the same folder (that
/// folder's Orca workspace), on the account the folder routes to, with the same conversation.
/// Only an idle chat moves unless forced. Until the chat is verified running in Orca, every
/// failure puts it back in its Herdr terminal as it was; after that the move stands, and a Herdr
/// tab hc did not remove is reported on the record. Each move is recorded in
/// `connection-moves.json`.
///
/// Herdr is reached only through `Herdr`, Orca only through `Orca`. Waiting for the turn to end,
/// copying the conversation to the folder's account, the move consent, ending the process and the
/// per-conversation move lock are `ChatMover.perform`'s, as for any other move.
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
    public struct Hooks: Sendable {
        public var sessions: @Sendable () -> [RunningSession]
        public var end: @Sendable (RunningSession) throws -> Bool
        public var sleep: @Sendable (TimeInterval) -> Void
        public var now: @Sendable () -> Date

        public init(
            sessions: @escaping @Sendable () -> [RunningSession], end: @escaping @Sendable (RunningSession) throws -> Bool,
            sleep: @escaping @Sendable (TimeInterval) -> Void, now: @escaping @Sendable () -> Date = { Date() }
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

    /// The first message of a forced chat in Orca: its turn was cut off in Herdr.
    static let continueMessage =
        "Spillover moved this chat from Herdr to Orca in the middle of your turn; the conversation and folder are the same. Carry on from where you stopped."
    /// The first message of a forced chat put back in Herdr.
    static let backMessage =
        "Spillover tried to move this chat to Orca in the middle of your turn and put it back here; the conversation and folder are the same. Carry on from where you stopped."

    private let env: SBEnvironment
    private let herdr: Herdr
    private let orca: Orca
    private let hooks: Hooks
    private let store: ConnectionMoveStore
    /// How many screens to look at (one every `poll` seconds) before giving up on Claude's prompt.
    private let attempts: Int
    private let poll: TimeInterval
    /// How long to wait for the chat's turn (and background tasks) to end before refusing.
    private let turnWait: TimeInterval

    public init(
        env: SBEnvironment, runner: CommandRunning = SystemCommandRunner(), hooks: Hooks? = nil, attempts: Int = 45,
        poll: TimeInterval = 2, turnWait: TimeInterval = 20
    ) {
        self.env = env
        self.herdr = Herdr(env: env, runner: runner)
        self.orca = Orca(env: env, runner: runner)
        self.hooks = hooks ?? .live(env: env)
        self.store = ConnectionMoveStore(env: env)
        self.attempts = attempts
        self.poll = poll
        self.turnWait = turnWait
    }

    /// Moves the chat in Herdr terminal `address`. Throws `Failure` when nothing was changed;
    /// otherwise returns the record, whose status says whether it moved or was put back.
    public func move(terminal address: String, force: Bool) async throws -> ConnectionMoveRecord {
        store.settle(now: hooks.now())
        // Checks first: nothing is touched until every one passes.
        guard orca.isFound else { throw Failure.refused("Orca's orca-ide command was not found.") }
        guard orca.serves() else { throw Failure.refused("Orca's runtime is not reachable: start Orca first.") }
        let shim = env.paths.shimsDir.appendingPathComponent("claude").path
        guard FileManager.default.isExecutableFile(atPath: shim) else { throw Failure.refused(Herdr.Failure.launcherMissing.localizedDescription) }
        guard herdr.isFound else { throw Failure.refused(Herdr.Failure.notFound.localizedDescription) }
        let socket = ConnectionSettingsStore(env: env).load().herdr.socket
        guard let info = herdr.info(of: HerdrTerminal(id: address, socket: socket)) else {
            throw Failure.refused("Herdr has no terminal \(address).")
        }
        guard info.isClaude else { throw Failure.refused("Terminal \(address) is not running a Claude chat.") }
        if !info.isIdle, !force { throw Failure.busy(info.status ?? "busy") }
        guard let session = Self.session(for: info, socket: socket, among: hooks.sessions()) else {
            throw Failure.refused("No Claude process was found for terminal \(address) (or more than one could be it).")
        }
        let terminal = HerdrTerminal(id: address, socket: session.herdr?.socket ?? socket)
        guard let conversation = session.conversationId ?? info.conversationId else {
            throw Failure.refused("The chat in \(address) has no conversation id to resume.")
        }
        guard let folder = session.cwd ?? info.cwd else { throw Failure.refused("The chat's folder is not known.") }
        let snapshot = herdr.snapshot(of: terminal)
            ?? Herdr.Snapshot(name: nil, labels: [:], keep: false, claudeOptions: Herdr.claudeOptions(in: info.argv))
        let forced = !info.isIdle
        guard let command = Herdr.restartLine(
            claude: shim, cwd: folder, conversationId: conversation, options: snapshot.claudeOptions,
            prompt: forced ? Self.continueMessage : nil)
        else {
            throw Failure.refused("The chat's folder holds characters Spillover does not type into a shell.")
        }
        let workspace = Self.workspace(for: folder, in: (try? orca.workspaces()) ?? [], caseInsensitive: env.caseInsensitivePaths)
        let profiles = (try? ProfileStore(env: env).all()) ?? []
        let (source, target, account) = try accounts(for: session, folder: folder, profiles: profiles)
        guard let lock = try ChatMover.lockMove(of: conversation, env: env) else {
            throw Failure.refused("Another move of this chat is under way.")
        }
        defer { lock.release() }

        var record = ConnectionMoveRecord(
            id: UUID().uuidString.lowercased(), conversationId: conversation, folder: folder, herdrTerminal: address,
            herdrSocket: terminal.socket, space: info.space, tab: info.tab, title: info.title, claudeOptions: snapshot.claudeOptions,
            herdrSnapshot: snapshot, account: account, orcaWorkspace: workspace, orcaTerminal: nil, forced: forced,
            status: .started, reason: nil, warning: nil, startedAt: hooks.now(), finishedAt: nil)

        // 1. End the chat in Herdr at its turn boundary (forced: now), with its conversation copied
        //    to the folder's account first. The record is written just before the process ends.
        let herdr = self.herdr, store = self.store, started = record
        let request = MoveRequest(session: session, conversationId: conversation, cwd: folder, source: source, target: target)
        do {
            _ = try await ChatMover(env: env).perform(
                request, automatic: false, profiles: profiles, stillBehind: { true }, stopsWork: { force },
                switching: { try? store.save(started) }, poll: min(poll, 1), maxWait: turnWait, force: force,
                alsoReady: { force || herdr.info(of: terminal)?.isIdle == true }, end: hooks.end, holding: lock)
        } catch MoveFailure.stillBusy {
            throw Failure.busy("still working (or a background task it started is)")
        } catch MoveFailure.notEnded {
            return try finish(&record, .failed, "Claude did not stop; its Herdr terminal was left as it is.")
        } catch let failure as MoveFailure {
            throw Failure.refused("The chat was not moved: \(failure.localizedDescription)")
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

        // 3. Wait for Claude's prompt in that terminal, declining what a move never accepts.
        var resumed: RunningSession?
        var declined: [ClaudeScreen.Dialog] = []
        var verified = false
        watching: for _ in 0..<attempts {
            hooks.sleep(poll)
            resumed = resumed ?? hooks.sessions().first {
                $0.orca?.terminal == handle && $0.herdr == nil && $0.conversationId == conversation
            }
            switch ClaudeScreen.read((try? orca.readTerminal(handle)) ?? []) {
            case .ready:
                if resumed != nil {
                    verified = true
                    break watching
                }
            case .dialog(let dialog) where dialog.isDeclined:
                // Each is declined once; one that stays up is left to run out the wait.
                if !declined.contains(dialog) {
                    declined.append(dialog)
                    try? orca.sendToTerminal(handle, text: "\u{1B}", enter: false)
                }
            case .dialog(let dialog):
                return try rollBack(&record, terminal: terminal, closing: handle, resumed: resumed, why: Self.why(dialog))
            case .waiting:
                continue
            }
        }
        guard verified else {
            return try rollBack(
                &record, terminal: terminal, closing: handle, resumed: resumed,
                why: "Claude did not get ready in Orca\(resumed == nil ? " (its process was not found)" : "")")
        }

        // 4. It runs in Orca: the move stands. Remove its Herdr terminal, with its tab.
        do {
            try herdr.remove(terminal)
        } catch {
            record.warning = "Herdr did not remove its old tab \(address) (\(error.localizedDescription)); close it there."
        }
        return try finish(&record, .moved, nil)
    }

    static func why(_ dialog: ClaudeScreen.Dialog) -> String {
        switch dialog {
        case .folderTrust: return "Claude asked in Orca whether to trust the folder; that is yours to answer"
        case .accountChoice: return "Claude asked in Orca which account to continue on; that is yours to answer"
        case .other(let asked): return "Claude asked something in Orca Spillover does not answer (\(asked))"
        case .lspPlugin, .autoModeDefault: return "Claude kept asking in Orca"
        }
    }

    /// The account the chat runs on now (where its conversation is) and the one its folder routes
    /// to (where it continues), as the Resolver decides.
    private func accounts(for session: RunningSession, folder: String, profiles: [Profile]) throws -> (Profile, Profile, String?) {
        let sourceId = SessionScanner.profileId(for: session, profiles: profiles, caseInsensitive: env.caseInsensitivePaths)
        let source = profiles.first { $0.id == sourceId } ?? .builtInDefault()
        switch Resolver(env: env).resolve(cwd: folder, preferring: sourceId, record: false) {
        case .unrouted:
            return (source, profiles.first { $0.id == Profile.defaultID } ?? .builtInDefault(), nil)
        case .refused(let refusal):
            throw Failure.refused(refusal.message)
        case .routed(let profile, _):
            return (source, profile, profile.id)
        }
    }

    /// Puts the chat back in its Herdr terminal as it was: ends the copy started in Orca (that one
    /// process only), closes the Orca terminal and resumes the conversation in Herdr with the
    /// terminal's name, labels, keep setting and claude's options; a forced chat is told to go on.
    private func rollBack(
        _ record: inout ConnectionMoveRecord, terminal: HerdrTerminal, closing handle: String? = nil,
        resumed: RunningSession? = nil, why: String
    ) throws -> ConnectionMoveRecord {
        let running = resumed ?? handle.flatMap { h in
            hooks.sessions().first { $0.orca?.terminal == h && $0.herdr == nil && $0.conversationId == record.conversationId }
        }
        if let running { _ = try? hooks.end(running) }
        if let handle { try? orca.closeTerminal(handle) }
        do {
            try herdr.restart(
                conversationId: record.conversationId, cwd: record.folder, in: terminal, keeping: record.herdrSnapshot,
                prompt: record.forced ? Self.backMessage : nil)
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

    /// The Claude process of a Herdr terminal: the one in front of it (its pid, when hc said),
    /// in that terminal of that core. Nil when none is, or when more than one could be.
    static func session(for info: Herdr.TerminalInfo, socket: String?, among sessions: [RunningSession]) -> RunningSession? {
        var candidates = sessions.filter { $0.herdr?.id == info.address && $0.orca == nil }
        if let socket { candidates = candidates.filter { $0.herdr?.socket == nil || $0.herdr?.socket == socket } }
        if let pid = info.pid { candidates = candidates.filter { $0.pid == pid } }
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// Orca's workspace for a folder: the one at that folder, else the deepest one holding it,
    /// else the folder itself.
    static func workspace(for folder: String, in workspaces: [Orca.Workspace], caseInsensitive: Bool) -> String {
        let holding = workspaces.filter { ChatMover.isInside(folder, folder: $0.path, caseInsensitive: caseInsensitive) }
        if let deepest = holding.max(by: { $0.path.count < $1.path.count }) { return deepest.selector }
        return "path:\(folder)"
    }
}
