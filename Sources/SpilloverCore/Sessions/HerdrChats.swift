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
    /// tells it to resume.
    public func continueMoved(_ request: MoveRequest, resumeWork: Bool) async -> ChatMove.Phase {
        guard let terminal = request.session.herdr else { return .failed("it does not run in a Herdr terminal") }
        do {
            try herdr.restart(conversationId: request.conversationId, cwd: request.cwd, in: terminal)
        } catch {
            return .failed(error.localizedDescription)
        }
        guard let started = await waitForChat(request.conversationId, on: request.target.id) else {
            return .failed("it did not start again on \(request.target.displayName); check its Herdr terminal")
        }
        guard resumeWork else { return .done }
        do {
            try await pause(settle)
            try herdr.send(ChatMover.movedMessage, to: started.herdr ?? terminal)
            return .resumed
        } catch {
            return .workStopped(error.localizedDescription)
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
                    // It ended by itself meanwhile.
                }
                try MoveConsents(env: env).grant(stop.conversationId, to: target.id)
                try herdr.restart(conversationId: stop.conversationId, cwd: session.cwd ?? stop.cwd, in: terminal)
                guard let started = await waitForChat(stop.conversationId, on: target.id) else {
                    return .failed("it did not start again on \(target.displayName); check its Herdr terminal")
                }
                chatTerminal = started.herdr ?? terminal
                try await pause(settle)
            }
            try herdr.send(LimitStops.message, to: chatTerminal)
            return .resumed
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Helpers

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
