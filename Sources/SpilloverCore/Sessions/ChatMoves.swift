import Foundation

/// A chat on its way to another account.
public struct ChatMove: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// Waiting for the current reply to finish (a chat is never moved mid-turn).
        case waiting
        case switching
        case done
        /// Moved while background work ran: that work stopped with the old process, and Spillover
        /// sent the chat "please resume all work" in its panel, so it restarts it on the new account.
        case resumed
        /// Moved while background work ran, but the chat could not be sent the resume message
        /// (why). Its next message continues on the new account.
        case workStopped(String?)
        /// The chat was closed before it could be ended; it continues on the new account the
        /// next time it is opened.
        case closed
        /// Restarted on the new account, but Claude waits for an answer in the chat (what, and
        /// where) before it continues: nothing was typed into it. `resumesWork`: its background
        /// work stopped with the move, so Continue should tell it to resume once answered.
        case needsYou(String, resumesWork: Bool)
        case failed(String)
    }

    public let conversationId: String
    public let folder: String
    public let toProfileId: String
    public let automatic: Bool
    public var phase: Phase
    public var finishedAt: Date?

    public init(
        conversationId: String, folder: String, toProfileId: String, automatic: Bool, phase: Phase,
        finishedAt: Date? = nil
    ) {
        self.conversationId = conversationId
        self.folder = folder
        self.toProfileId = toProfileId
        self.automatic = automatic
        self.phase = phase
        self.finishedAt = finishedAt
    }

    public var inProgress: Bool { phase == .waiting || phase == .switching }

    /// Automatic moves of the same chat are not retried for a while after one finished or failed.
    public func blocksAutomaticRetry(now: Date) -> Bool {
        if inProgress { return true }
        guard let finishedAt else { return false }
        return now.timeIntervalSince(finishedAt) < 10 * 60
    }
}

public enum MoveFailure: Error, Equatable, LocalizedError {
    case stillBusy
    case transcriptMissing
    /// The chat's process could not be ended (it still runs, on its current account).
    case notEnded
    /// Another move of the same conversation is under way (Auto, the app or the command line).
    case alreadyMoving
    /// While the move waited, its account was taken out of the ones chosen for the folder's Auto.
    case noLongerChosen

    public var errorDescription: String? {
        switch self {
        case .stillBusy:
            return "the chat (or a background task it started) was still working. It keeps its current account; try again when it is idle."
        case .transcriptMissing:
            return "its conversation file was not found, so it was left running on its current account."
        case .notEnded:
            return "its process could not be ended, so it was left running on its current account."
        case .alreadyMoving:
            return "another move of this chat is under way, so this one was not started."
        case .noLongerChosen:
            return "while it waited, the chosen accounts of its folder changed and no longer include the one it was going to. It keeps its current account; move it again to use one of them."
        }
    }
}

/// A chat whose folder now uses another account, ready to be moved there.
public struct MoveRequest: Equatable, Sendable {
    public let session: RunningSession
    public let conversationId: String
    public let cwd: String
    public let source: Profile
    public let target: Profile
}

/// Moving chats between accounts. A move keeps the conversation: its transcript is copied to the
/// new account and the chat's process is ended at a turn boundary with no background task
/// running; the chat stays in its panel and its next message starts it on the new account through
/// the launcher. Typing into a chat's panel is the front end's business; everything else is here.
public struct ChatMover {
    /// What asking to move a chat leads to, before anything is done.
    public enum Check: Equatable {
        case start(MoveRequest)
        /// Nothing to do and nothing to tell (an automatic move, a demo home, a move under way).
        case skip
        /// Not moved; tell the user why.
        case info(String)
        case error(String)
        /// A move the user asked for that needs their confirmation first (the warning to show).
        /// Asked again with `confirmed`, it starts.
        case confirm(String, MoveRequest)
    }

    /// What a move needs to know about the account it would go to.
    public struct TargetFacts: Equatable, Sendable {
        /// The login belongs to an organization (Team or Enterprise): its admins may be able to
        /// read chats moved there.
        public var isOrganization = false
        /// The person allowed Auto to move chats into this organization account.
        public var allowsAutomaticMoves = false
        /// The account has been through Claude's first-run screens (it shows them once).
        public var completedFirstRun = true

        public init(isOrganization: Bool = false, allowsAutomaticMoves: Bool = false, completedFirstRun: Bool = true) {
            self.isOrganization = isOrganization
            self.allowsAutomaticMoves = allowsAutomaticMoves
            self.completedFirstRun = completedFirstRun
        }

        /// What this machine knows about `profile`.
        public static func live(_ profile: Profile, env: SBEnvironment) -> TargetFacts {
            TargetFacts(
                isOrganization: AccountPlans(env: env).isOrganization(profile),
                allowsAutomaticMoves: AutoPolicyStore(env: env).current().organizationMoves.contains(profile.id),
                completedFirstRun: ClaudeAccountState(env: env).hasCompletedFirstRun(profile))
        }
    }

    /// The warning shown before a chat moves into an organization account.
    public static func organizationWarning(_ target: Profile) -> String {
        "\(target.displayName) belongs to an organization; its admins may be able to read chats moved there, with their history. Move this chat anyway?"
    }

    /// How a move's waiting and ending went; the caller confirms the account afterwards.
    public enum Ending: Equatable, Sendable {
        /// An automatic move dropped because the chat's account has room again.
        case dropped
        /// The chat was closed before it could be ended: the copy is in place.
        case closed
        /// The process was ended. With background work, that work stopped with it.
        case ended(hadBackgroundWork: Bool)
    }

    /// Typed into a chat whose background work stopped with a move.
    public static let movedMessage = "The account switched. Please resume all work."

    /// Pure rule (tested): whether a moved chat is told `movedMessage`. Only an automatic move
    /// whose chat had background work, with resuming chats on: a chat the person moved
    /// themselves is left for them to continue. (Resuming after a usage limit is LimitStops.)
    public static func tellsMovedChatToResume(automatic: Bool, hadBackgroundWork: Bool, resumeChats: Bool) -> Bool {
        automatic && hadBackgroundWork && resumeChats
    }

    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    // MARK: Deciding

    /// Whether `assessment` can be moved to the account its folder now uses. Automatic moves stay
    /// silent when they cannot go ahead; a move the user asked for says why.
    ///
    /// `targetFacts` describes the account a chat would move to (nil: nothing known, as in tests
    /// of other rules). An automatic move never goes into an organization account the person did
    /// not allow, nor into an account that would stop the chat on Claude's first-run screens; a
    /// move the user asked for into an organization account needs `confirmed`.
    public static func check(
        _ assessment: SessionAssessment, automatic: Bool, profiles: [Profile], demo: Bool, inProgress: Bool,
        editorConnected: (Editor) -> Bool, loggedOut: (String) -> Bool, herdr: Bool = false,
        confirmed: Bool = false, targetFacts: ((Profile) -> TargetFacts)? = nil, orca: Bool = false
    ) -> Check {
        let check = checkSession(
            assessment, automatic: automatic, profiles: profiles, demo: demo, inProgress: inProgress,
            editorConnected: editorConnected, loggedOut: loggedOut, herdr: herdr, orca: orca)
        guard case .start(let request) = check, let facts = targetFacts?(request.target) else { return check }
        if automatic {
            if facts.isOrganization && !facts.allowsAutomaticMoves { return .skip }
            if !facts.completedFirstRun { return .skip }
            return check
        }
        if facts.isOrganization && !confirmed { return .confirm(organizationWarning(request.target), request) }
        return check
    }

    private static func checkSession(
        _ assessment: SessionAssessment, automatic: Bool, profiles: [Profile], demo: Bool, inProgress: Bool,
        editorConnected: (Editor) -> Bool, loggedOut: (String) -> Bool, herdr: Bool, orca: Bool
    ) -> Check {
        guard !demo else { return .skip }
        guard case .stale(let expectedID) = assessment.state,
            let target = profiles.first(where: { $0.id == expectedID })
        else { return .skip }
        let session = assessment.session
        // An Orca chat (with Orca set up through Spillover) is ended between turns; Orca starts it
        // again through Spillover's claude on its next message, on the folder's account.
        if session.editor == nil, let chat = session.orca, chat.isChat, let cwd = session.cwd {
            guard orca else {
                return automatic ? .skip : .error("Turn on Orca under Setup first; until then Orca's chats cannot change account.")
            }
            guard let id = session.conversationId else { return automatic ? .skip : .info("Orca did not say which conversation this chat holds; send it a message and try again.") }
            if inProgress { return .skip }
            if loggedOut(target.id) {
                return automatic ? .skip : .error("\(target.displayName) is not logged in. Log in under Accounts first.")
            }
            guard let source = assessment.actualProfileId.flatMap({ s in profiles.first { $0.id == s } }) else { return .skip }
            return .start(MoveRequest(session: session, conversationId: id, cwd: cwd, source: source, target: target))
        }
        // A chat in a Herdr terminal (with Herdr on) is restarted in its terminal by Spillover.
        if herdr, session.editor == nil, session.herdr != nil, let cwd = session.cwd {
            guard let id = session.conversationId else {
                return automatic ? .skip : .info("This chat started before Herdr was turned on in Setup, so Spillover cannot find its history. Start it again to switch account (claude -r continues the last one).")
            }
            if inProgress { return .skip }
            if loggedOut(target.id) {
                return automatic ? .skip : .error("\(target.displayName) is not logged in. Log in under Accounts first.")
            }
            guard let source = assessment.actualProfileId.flatMap({ s in profiles.first { $0.id == s } }) else { return .skip }
            return .start(MoveRequest(session: session, conversationId: id, cwd: cwd, source: source, target: target))
        }
        guard let cwd = session.cwd, let editor = session.editor else {
            return automatic ? .skip : .info("Terminal chats keep their account until you start them again (claude -r continues the last one).")
        }
        // The extension resumes a chat by its id when its next message is sent.
        guard let id = session.conversationId else {
            return automatic ? .skip : .info("Reload the \(folderName(cwd)) window instead: its chats restart on the new account with their history.")
        }
        if inProgress { return .skip }
        // Without the launcher in the editor, a restarted chat would not change account.
        guard editorConnected(editor) else {
            return automatic ? .skip : .error("Connect \(editor.displayName) under Setup first; until then its chats cannot change account.")
        }
        if loggedOut(target.id) {
            return automatic ? .skip : .error("\(target.displayName) is not logged in. Log in under Accounts first.")
        }
        guard let source = assessment.actualProfileId.flatMap({ s in profiles.first { $0.id == s } }) else { return .skip }
        return .start(MoveRequest(session: session, conversationId: id, cwd: cwd, source: source, target: target))
    }

    /// Auto folders: the open chats to move off an account that ran low, at their next idle moment.
    public static func automaticCandidates(
        _ sessions: [SessionAssessment], policy: AutoPolicy, moves: [String: ChatMove],
        snapshots: [String: UsageSnapshot], now: Date, resolution: (String) -> Resolution, herdr: Bool = false,
        orca: Bool = false
    ) -> [SessionAssessment] {
        guard policy.moveOpenChats else { return [] }
        return sessions.filter { a in
            guard case .stale(let expected) = a.state, let cwd = a.session.cwd,
                a.session.editor != nil || (herdr && a.session.herdr != nil) || (orca && a.session.orca?.isChat == true),
                let id = a.session.conversationId, moves[id]?.blocksAutomaticRetry(now: now) != true,
                case .routed(_, let route) = resolution(cwd), route.profileId == Profile.autoID,
                // Never move a chat onto an account that has no room either.
                !policy.isOutOfRoom(snapshots[expected], now: now)
            else { return false }
            return true
        }
    }

    /// "Move work to …": which folders get `to` and which only have their chats moved. Folders
    /// assigned to `from` are reassigned; Auto folders keep Auto (their chats move because `from`
    /// ran low); folders pinned to a third account are left alone; open folders without an
    /// assignment that run on `from` get `to`.
    public static func moveWorkPlan(
        from: String, routes: [Route], openFoldersRunningFrom: [String], resolution: (String) -> Resolution
    ) -> (reassign: [String], restartOnly: [String]) {
        var reassign: [String] = []
        var restartOnly: [String] = []
        for r in routes where r.profileId == from { reassign.append(r.folder) }
        for folder in openFoldersRunningFrom {
            switch resolution(folder) {
            case .unrouted where from == Profile.defaultID:
                reassign.append(folder)
            case .routed(_, let route) where route.profileId == Profile.autoID:
                restartOnly.append(folder)
            default:
                break
            }
        }
        return (Set(reassign).sorted(), Set(restartOnly).sorted())
    }

    /// Chats grouped by the folder that decides their account (the assigned folder, or the chat's
    /// own folder when nothing is assigned), in first-seen order. Background helpers are not chats.
    public static func windows(
        _ sessions: [SessionAssessment], resolution: (String) -> Resolution
    ) -> [(folder: String, sessions: [SessionAssessment])] {
        var order: [String] = []
        var groups: [String: [SessionAssessment]] = [:]
        for a in sessions {
            guard let cwd = a.session.cwd, a.state != .background else { continue }
            var folder = cwd
            if case .routed(_, let route) = resolution(cwd) { folder = route.folder }
            if groups[folder] == nil { order.append(folder) }
            groups[folder, default: []].append(a)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    /// True when `cwd` is `folder` or inside it.
    public static func isInside(_ cwd: String?, folder: String, caseInsensitive: Bool) -> Bool {
        guard let cwd,
            let c = PathNormalizer.normalize(cwd, caseInsensitive: caseInsensitive)?.key,
            let f = PathNormalizer.normalize(folder, caseInsensitive: caseInsensitive)?.key
        else { return false }
        return c == f || c.hasPrefix(f.hasSuffix("/") ? f : f + "/")
    }

    /// A chat is ready to be ended when its turn is over (a stalled turn counts only for a move the
    /// user asked for) and, unless background work may stop, no background task it started runs.
    public static func isReady(_ transcript: URL, since: Date?, acceptStalled: Bool, waitsForTasks: Bool) -> Bool {
        if waitsForTasks, !ConversationActivity.pendingBackgroundTasks(transcript: transcript, since: since).isEmpty {
            return false
        }
        switch ConversationActivity.state(transcript: transcript) {
        case .idle: return true
        case .stalled: return acceptStalled
        case .busy: return false
        }
    }

    // MARK: Moving

    /// One move of a conversation at a time, across processes: Auto, the app and the command line
    /// all take it before they end a chat. Nil when another move holds it.
    public static func lockMove(of conversationId: String, env: SBEnvironment) throws -> SafeFS.HeldLock? {
        guard let id = ConversationID.valid(conversationId) else { throw MoveFailure.transcriptMissing }
        return try SafeFS.holdLock(env.paths.root.appendingPathComponent("locks/move-\(id).lock"))
    }

    /// True while some move holds the conversation's lock.
    public static func isMoving(_ conversationId: String, env: SBEnvironment) -> Bool {
        guard let lock = try? lockMove(of: conversationId, env: env) else { return ConversationID.valid(conversationId) != nil }
        lock.release()
        return false
    }

    /// Waits for the chat's next turn boundary (up to `maxWait`), copies its conversation to the
    /// target account, checks again, and ends its process.
    ///
    /// Background tasks (subagents, background commands) live in the chat's process and stop
    /// with it, so a move waits for them unless `stopsWork` says the work may stop (the chat is
    /// told to resume it after the switch, or its account is about to stop working anyway).
    /// `stillBehind` is asked on every poll of an automatic move; once it says no, the move is
    /// dropped. `switching` is called just before the process is ended.
    ///
    /// The folder's chosen accounts may change while a move waits: they are read again right before
    /// anything is copied, and before the process is ended. A move to an account no longer among
    /// them stops (an automatic one is dropped, and the next check picks a new target).
    ///
    /// `force` ends the chat without waiting for its turn to end (the person asked for that);
    /// `alsoReady` is one more condition checked with the turn boundary, both times. `end` ends the
    /// process (tests stand in for it). The conversation's move lock is taken for the whole move
    /// unless the caller passes the one it holds.
    public func perform(
        _ request: MoveRequest, automatic: Bool, profiles: [Profile],
        stillBehind: @escaping @Sendable () async -> Bool,
        stopsWork: @escaping @Sendable () async -> Bool,
        switching: @escaping @Sendable () async -> Void,
        poll: TimeInterval = 5, maxWait: TimeInterval = 6 * 3600,
        force: Bool = false,
        alsoReady: @escaping @Sendable () async -> Bool = { true },
        end: @escaping @Sendable (RunningSession) throws -> Bool = { try ChatMover.end($0) },
        holding held: SafeFS.HeldLock? = nil
    ) async throws -> Ending {
        let lock = try held ?? Self.lockMove(of: request.conversationId, env: env)
        guard lock != nil else { throw MoveFailure.alreadyMoving }
        defer { if held == nil { lock?.release() } }
        let conversations = ConversationStore(env: env)
        let id = request.conversationId, cwd = request.cwd, session = request.session
        var hadBackgroundWork = false
        var ready = false
        let readyNow = { (transcript: URL, waitsForTasks: Bool) async -> Bool in
            guard force || Self.isReady(transcript, since: session.startedAt, acceptStalled: !automatic, waitsForTasks: waitsForTasks)
            else { return false }
            return await alsoReady()
        }
        let resolver = Resolver(env: env)
        let stillChosen = { request.target.id == request.source.id || resolver.allowsAuto(request.target.id, in: cwd) }
        let deadline = Date().addingTimeInterval(maxWait)
        while Date() < deadline {
            if automatic, !(await stillBehind()) { return .dropped }
            guard let transcript = conversations.transcript(id: id, cwd: cwd, in: request.source) else {
                throw MoveFailure.transcriptMissing
            }
            let waitsForTasks = !(await stopsWork())
            // Copy, and check again right before ending the process: a prompt sent during the copy
            // would otherwise be cut off.
            if await readyNow(transcript, waitsForTasks) {
                if stillChosen() { try conversations.ensure(id: id, cwd: cwd, target: request.target, among: profiles) }
                let readyStill = await readyNow(transcript, waitsForTasks)
                guard stillChosen() else {
                    if automatic { return .dropped }
                    throw MoveFailure.noLongerChosen
                }
                if readyStill {
                    try MoveConsents(env: env).grant(id, to: request.target.id)
                    hadBackgroundWork = !ConversationActivity.pendingBackgroundTasks(
                        transcript: transcript, since: session.startedAt
                    ).isEmpty
                    ready = true
                    break
                }
            }
            try await Task.sleep(nanoseconds: UInt64(poll * 1_000_000_000))
        }
        guard ready else { throw MoveFailure.stillBusy }

        await switching()
        do {
            guard try end(session) else { throw MoveFailure.notEnded }
        } catch SessionControl.EndError.notTheSameSession {
            // Closed meanwhile, if it is really gone; a process still running was not moved.
            guard SessionControl.isGone(session) else { throw MoveFailure.notEnded }
            conversations.settle(id: id, cwd: cwd, on: request.target, among: profiles)
            return .closed
        }
        conversations.settle(id: id, cwd: cwd, on: request.target, among: profiles)
        // Nothing is opened in the editor: a chat ended this way keeps its conversation in its
        // panel, and its next message starts it again through the launcher on the folder's
        // account. (Opening the folder or a session link could open a second window or a second
        // copy of the chat in whichever window is in front.)
        return .ended(hadBackgroundWork: hadBackgroundWork)
    }

    /// Ends a chat's process: SIGINT, then SIGTERM if it is still running after five seconds.
    /// Returns whether it stopped. Throws `notTheSameSession` when the pid is no longer that chat.
    @discardableResult
    public static func end(_ session: RunningSession) throws -> Bool {
        try SessionControl.end(session)
        if waitForExit(session.pid) { return true }
        try? SessionControl.end(session, force: true)
        return waitForExit(session.pid)
    }

    private static func waitForExit(_ pid: Int32) -> Bool {
        for _ in 0..<25 where SessionControl.isRunning(pid) { Thread.sleep(forTimeInterval: 0.2) }
        return !SessionControl.isRunning(pid)
    }

    /// The chat starts again only when its next message is sent, through the launcher, on the
    /// folder's account. So no process is the usual outcome; a process for this chat that does
    /// start within `attempts` seconds must be on the target account.
    public static func confirmAccount(
        conversationId id: String, on target: Profile, env: SBEnvironment, attempts: Int = 20, interval: TimeInterval = 1
    ) async -> ChatMove.Phase {
        let profiles = (try? ProfileStore(env: env).all()) ?? []
        for _ in 0..<attempts {
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            guard let s = SessionScanner(env: env).scan().first(where: { $0.conversationId == id }) else { continue }
            let actual = SessionScanner.profileId(for: s, profiles: profiles, caseInsensitive: env.caseInsensitivePaths)
            if actual == target.id { return .done }
            return .failed("it restarted on \(actual ?? "an unknown account") instead. Is the editor connected under Setup?")
        }
        return .done
    }

    /// How a front end should present a finished move.
    public enum Notice: String, Equatable, Sendable { case success, info, error }

    /// The sentence a front end shows when a move finishes.
    public static func outcomeMessage(_ phase: ChatMove.Phase, target: Profile, folder: String) -> (notice: Notice, text: String)? {
        let name = folderName(folder)
        switch phase {
        case .done:
            // The extension asks which account it is on once per window, so its Account panel
            // keeps the old email until the window reloads; the chat itself is already moved.
            return (.success, "\(name) chat moved to \(target.displayName) with its history: its next message runs there. Claude's Account panel shows the new email after you reload the window.")
        case .resumed:
            return (.success, "\(name) chat moved to \(target.displayName) and was told to resume its work there (\"\(movedMessage)\"); it restarts its background tasks itself.")
        case .workStopped(let why):
            return (.info, "\(name) chat moved to \(target.displayName); its background work stopped with the move\(why.map { " and it could not be resumed (\($0))" } ?? ""). Send it a message (for example \"resume all work\") to continue on \(target.displayName).")
        case .closed:
            return (.info, "The \(name) chat was closed. It continues on \(target.displayName), with its history, when you reopen it.")
        case .needsYou(let what, let resumesWork):
            let then = resumesWork
                ? "then press Continue under Sessions (or send it \"resume all work\") so it resumes its work there"
                : "then it continues there with your next message"
            return (.info, "\(name) chat moved to \(target.displayName), but Claude is waiting for your answer: \(what). Open the chat and answer Claude's question; \(then).")
        case .failed(let why):
            return (.error, "Could not move the \(name) chat: \(why)")
        case .waiting, .switching:
            return nil
        }
    }

    static func folderName(_ path: String) -> String { (path as NSString).lastPathComponent }
}
