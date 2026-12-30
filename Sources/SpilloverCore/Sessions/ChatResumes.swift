import Foundation

/// A chat stopped by a usage limit (or paused at a cap), with what Spillover knows about resuming it.
public struct StoppedChat: Identifiable, Equatable, Sendable {
    public let stop: LimitStop
    public let entry: LimitResumeLog.Entry
    /// The account the chat will continue on (its own, or Auto's pick); nil when its folder is refused.
    public let targetProfileId: String?
    /// When Spillover expects to resume it, while its account has no room yet.
    public let expected: Date?
    /// Paused by Spillover at a cap the user set, rather than stopped by Claude at a limit.
    public let pausedAtCap: Bool

    /// Why its folder is refused, when `targetProfileId` is nil.
    public let problem: String?

    public var id: String { stop.conversationId }

    public init(
        stop: LimitStop, entry: LimitResumeLog.Entry, targetProfileId: String?, expected: Date?, pausedAtCap: Bool,
        problem: String? = nil
    ) {
        self.stop = stop
        self.entry = entry
        self.targetProfileId = targetProfileId
        self.expected = expected
        self.pausedAtCap = pausedAtCap
        self.problem = problem
    }
}

/// A stopped chat whose account has had room long enough: resume it on `target`.
public struct DueResume: Equatable, Sendable {
    public let stop: LimitStop
    public let target: String
}

public enum ResumeFailure: Error, Equatable, LocalizedError {
    case stillOnOldAccount

    public var errorDescription: String? {
        switch self {
        case .stillOnOldAccount: return "its chat kept running on the account that hit the limit."
        }
    }
}

/// Resuming chats after a usage limit reset or a cap: which chats stopped, since when their account
/// has room, which are due, and getting a due chat onto the right account. Typing the resume
/// message into the chat's panel is the front end's business.
public struct ChatResumes {
    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    /// Chats Claude stopped at a limit and chats Spillover paused at a cap (the later stop of a
    /// chat wins), oldest first, with each one's target account and expected resume time. With
    /// `record`, the resume log notes each stop and since when its account has room (the log is
    /// what keeps Spillover acting once per stop); without, nothing is written.
    public func scan(
        profiles: [Profile], snapshots: [String: UsageSnapshot], caps: [String: AccountCap], record: Bool,
        now: Date = Date()
    ) -> (chats: [StoppedChat], due: [DueResume]) {
        let resolver = Resolver(env: env)
        let log = LimitResumeLog(env: env)
        let known = record ? [:] : log.entries()
        let history = UsageHistory(env: env)
        var byChat: [String: (LimitStop, Bool)] = [:]
        for stop in LimitStops(env: env).scan(profiles: profiles, now: now) { byChat[stop.conversationId] = (stop, false) }
        for stop in CapPauses(env: env).stops(profiles: profiles, now: now)
        where (byChat[stop.conversationId]?.0.stoppedAt ?? .distantPast) < stop.stoppedAt {
            byChat[stop.conversationId] = (stop, true)
        }
        var chats: [StoppedChat] = []
        var due: [DueResume] = []
        for (stop, pausedAtCap) in byChat.values.sorted(by: { $0.0.stoppedAt < $1.0.stoppedAt }) {
            var target: String?
            var problem: String?
            switch resolver.resolve(cwd: stop.cwd, preferring: stop.profileId, record: false) {
            case .routed(let p, _): target = p.id
            case .unrouted: target = Profile.defaultID
            case .refused(let refusal): problem = refusal.message
            }
            let snapshot = target.flatMap { snapshots[$0] }
            let cap = target.flatMap { caps[$0] }
            let room = target.flatMap {
                LimitStops.roomSince(snapshot, history: history.load(profileId: $0), after: stop.stoppedAt, cap: cap)
            }
            let entry: LimitResumeLog.Entry
            if record {
                entry = log.note(stop, roomSince: room)
            } else {
                var e = known[stop.conversationId] ?? LimitResumeLog.Entry(stoppedAt: stop.stoppedAt, roomSince: room)
                if e.roomSince == nil { e.roomSince = room }
                entry = e
            }
            chats.append(
                StoppedChat(
                    stop: stop, entry: entry, targetProfileId: target,
                    expected: entry.roomSince.map { $0.addingTimeInterval(LimitStops.grace) }
                        ?? LimitStops.expectedResume(snapshot, now: now, cap: cap),
                    pausedAtCap: pausedAtCap, problem: problem))
            if LimitResumeLog.isDue(entry, now: now), let target { due.append(DueResume(stop: stop, target: target)) }
        }
        return (chats, due)
    }

    /// A chat keeps the account its process started on: a message typed into a chat whose process
    /// still runs on the account that hit the limit goes to that account and hits the limit again.
    /// So when the chat's process runs on another account than `target`, it is ended first (it is
    /// between turns, stopped by the limit); the message then starts it again through the
    /// launcher, on `target` and with its history. Chats started without an id in their arguments
    /// cannot be matched to a process and are left as they are.
    public func endElsewhere(_ stop: LimitStop, target: String, profiles: [Profile]) throws {
        let running = SessionScanner(env: env).scan().filter { $0.conversationId == stop.conversationId }
        for session in running {
            let on = SessionScanner.profileId(for: session, profiles: profiles, caseInsensitive: env.caseInsensitivePaths)
            guard on != target else { continue }
            do {
                guard try ChatMover.end(session) else { throw ResumeFailure.stillOnOldAccount }
            } catch SessionControl.EndError.notTheSameSession {
                // Ended by itself meanwhile, if it is really gone; otherwise it still runs there.
                guard SessionControl.isGone(session) else { throw ResumeFailure.stillOnOldAccount }
                continue
            }
        }
        // Its next message continues it on `target`, which the person's Auto folder (or their
        // Continue) chose: Claude does not ask again whether to continue on that login.
        try MoveConsents(env: env).grant(stop.conversationId, to: target)
    }

    /// After the resume message went out: whether the chat's newest transcript shows it took,
    /// checked every `interval` seconds, `attempts` times.
    public func confirmResumed(
        _ stop: LimitStop, profiles: [Profile], attempts: Int = 12, interval: TimeInterval = 2.5
    ) async -> Bool {
        for _ in 0..<attempts {
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            let newest = ConversationStore(env: env).holders(id: stop.conversationId, cwd: stop.cwd, among: profiles).first
            if let newest, LimitStops.wasResumed(stop, transcript: newest.file) { return true }
        }
        return false
    }
}
