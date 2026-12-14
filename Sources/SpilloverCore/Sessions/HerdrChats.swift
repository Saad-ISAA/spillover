import Foundation

/// Chats running in Herdr terminals: moving them to another account and resuming them after a
/// limit, through the `Herdr` adapter. A chat ended in a terminal does not come back by itself
/// (an editor panel starts it again on its next message), so Spillover starts it again in its
/// terminal, through its own claude so the folder's account and the history apply, then types
/// the message there.
public struct HerdrChats {
    public enum ResumeOutcome: Equatable, Sendable {
        /// The chat does not run in a Herdr terminal: the front end's other ways apply.
        case notReachable
        case resumed
        /// Claude waits for an answer in the chat (why, and where): nothing was typed.
        case needsYou(String)
        case failed(String)
    }

    private let env: SBEnvironment
    private let herdr: Herdr
    private let sessions: @Sendable () -> [RunningSession]
    private let end: @Sendable (RunningSession) throws -> Bool
    private let attempts: Int
    private let interval: TimeInterval
    private let settle: TimeInterval

    /// `sessions` and `end` default to the running processes; tests pass their own. A restarted
    /// chat is looked for `attempts` times, `interval` seconds apart, and given `settle` seconds
    /// to draw its prompt before anything is typed into it.
    public init(
        env: SBEnvironment, runner: CommandRunning = SystemCommandRunner(),
        sessions: (@Sendable () -> [RunningSession])? = nil,
        end: @escaping @Sendable (RunningSession) throws -> Bool = { try ChatMover.end($0) },
        attempts: Int = 30, interval: TimeInterval = 1, settle: TimeInterval = 3
    ) {
        self.env = env
        self.herdr = Herdr(env: env, runner: runner)
        self.sessions = sessions ?? { SessionScanner(env: env).scan() }
        self.end = end
        self.attempts = attempts
        self.interval = interval
        self.settle = settle
    }

    // MARK: Moves

    /// After a move ended a chat that runs in a Herdr terminal: starts it again there on the
    /// target account and, with `resumeWork` (its background work stopped with the old process),
    /// tells it to resume. A restarted chat that waits on one of Claude's questions (first-run
    /// screens, folder trust, which login to use) is never typed into: `needsYou` says so.
    public func continueMoved(_ request: MoveRequest, resumeWork: Bool) async -> ChatMove.Phase {
        guard let terminal = request.session.herdr else { return .failed("it does not run in a Herdr terminal") }
        do {
            try herdr.restart(conversationId: request.conversationId, cwd: request.cwd, in: terminal)
        } catch Herdr.Failure.blocked {
            return .needsYou(question(on: request.target, in: terminal, kind: nil), resumesWork: resumeWork)
        } catch {
            return .failed(error.localizedDescription)
        }
        guard let started = await waitForChat(request.conversationId, on: request.target.id) else {
            return .failed("it did not start again on \(request.target.displayName); check its Herdr terminal")
        }
        let chatTerminal = started.herdr ?? terminal
        try? await pause(settle)
        if let waiting = await waitingOnAQuestion(chatTerminal) {
            return .needsYou(question(on: request.target, in: chatTerminal, kind: waiting.kind), resumesWork: resumeWork)
        }
        guard resumeWork else { return .done }
        do {
            try herdr.send(ChatMover.movedMessage, to: chatTerminal)
            return .resumed
        } catch Herdr.Failure.blocked {
            return .needsYou(question(on: request.target, in: chatTerminal, kind: nil), resumesWork: true)
        } catch {
            return .workStopped(error.localizedDescription)
        }
    }

    /// Continue: after the person answered Claude's question, types `message` into the chat's
    /// Herdr terminal (unless it still waits on a question).
    public func continueWaiting(conversationId: String, message: String, profiles: [Profile]) async -> ResumeOutcome {
        guard let session = sessions().first(where: { $0.conversationId == conversationId && $0.herdr != nil && $0.editor == nil }),
            let terminal = session.herdr
        else { return .notReachable }
        let on = SessionScanner.profileId(for: session, profiles: profiles, caseInsensitive: env.caseInsensitivePaths)
        let account = profiles.first { $0.id == on } ?? Profile.builtInDefault()
        do {
            try herdr.send(message, to: terminal)
            return .resumed
        } catch Herdr.Failure.blocked {
            return .needsYou(question(on: account, in: terminal, kind: herdr.status(of: terminal)?.kind))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Resuming after a limit

    /// Resumes a chat stopped by a limit that runs in a Herdr terminal: on its own account the
    /// message is typed straight in; on another account the chat is ended (it is between turns),
    /// started again there with its history, and then told to resume.
    public func resume(_ stop: LimitStop, target: Profile, profiles: [Profile]) async -> ResumeOutcome {
        let running = sessions().filter { $0.conversationId == stop.conversationId && $0.herdr != nil && $0.editor == nil }
        guard let session = running.first, let terminal = session.herdr else { return .notReachable }
        let on = SessionScanner.profileId(for: session, profiles: profiles, caseInsensitive: env.caseInsensitivePaths)
        var chatTerminal = terminal
        do {
            if on != target.id {
                do {
                    guard try end(session) else { return .failed(ResumeFailure.stillOnOldAccount.localizedDescription) }
                } catch SessionControl.EndError.notTheSameSession {
                    // It ended by itself meanwhile, if it is really gone.
                    guard SessionControl.isGone(session) else {
                        return .failed(ResumeFailure.stillOnOldAccount.localizedDescription)
                    }
                }
                try MoveConsents(env: env).grant(stop.conversationId, to: target.id)
                try herdr.restart(conversationId: stop.conversationId, cwd: session.cwd ?? stop.cwd, in: terminal)
                guard let started = await waitForChat(stop.conversationId, on: target.id) else {
                    return .failed("it did not start again on \(target.displayName); check its Herdr terminal")
                }
                chatTerminal = started.herdr ?? terminal
                try await pause(settle)
                if let waiting = await waitingOnAQuestion(chatTerminal) {
                    return .needsYou(question(on: target, in: chatTerminal, kind: waiting.kind))
                }
            }
            try herdr.send(LimitStops.message, to: chatTerminal)
            return .resumed
        } catch Herdr.Failure.blocked {
            return .needsYou(question(on: target, in: chatTerminal, kind: herdr.status(of: chatTerminal)?.kind))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Helpers

    /// The terminal's status once its program says what it is doing: a status when it waits on a
    /// question, nil when it does not (or has not said after five looks, `interval` apart).
    func waitingOnAQuestion(_ terminal: HerdrTerminal) async -> Herdr.Status? {
        let looks = max(min(attempts, 5), 1)
        for look in 0..<looks {
            if let status = herdr.status(of: terminal) { return status.isWaitingOnAQuestion ? status : nil }
            if look < looks - 1 { try? await pause(interval) }
        }
        return nil
    }

    /// What the chat waits on, and where, in words for the person.
    func question(on account: Profile, in terminal: HerdrTerminal, kind: String?) -> String {
        let what: String
        if !ClaudeAccountState(env: env).hasCompletedFirstRun(account) {
            what = "Claude's first-run screens for \(account.displayName), which every account shows once"
        } else if kind == "permission" {
            what = "a permission request"
        } else if kind == "auth" {
            what = "a sign-in"
        } else {
            what = "a question before it continues (such as trusting the folder or which login to use)"
        }
        return "\(what), in Herdr terminal \(terminal.id)"
    }

    /// The chat's process once it runs on `profileId`, or nil after `attempts` looks.
    func waitForChat(_ conversationId: String, on profileId: String) async -> RunningSession? {
        let profiles = (try? ProfileStore(env: env).all()) ?? [Profile.builtInDefault()]
        for _ in 0..<max(attempts, 1) {
            let found = sessions().first {
                $0.conversationId == conversationId
                    && SessionScanner.profileId(for: $0, profiles: profiles, caseInsensitive: env.caseInsensitivePaths) == profileId
            }
            if let found { return found }
            try? await pause(interval)
        }
        return nil
    }

    private func pause(_ seconds: TimeInterval) async throws {
        guard seconds > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}
