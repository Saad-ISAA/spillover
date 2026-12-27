import Foundation

/// One place that refreshes every account's limits and remembers when, by what, and how each
/// account fared, so that two refreshers never ask Claude twice in the same stretch.
///
/// The apps refresh every `cadence` while they run (the Mac app and the Linux app both check every
/// sixth 30-second tick). The background refresher (`spillover usage --refresh --if-due`, run by
/// the `spillover-usage.timer` systemd user unit on Linux) is only a fallback: it refreshes when no
/// one has within the cadence, and leaves a little more room when an app did the last one, since
/// that app is probably still running and about to check again.
///
/// The record (`~/.spillover/usage/refresh.json`, owner-only) holds times, the refresher's kind
/// and one word per account. No login data, email or Claude output is kept or printed.
public struct LimitsRefresh {
    /// How often limits are refreshed: what the apps do (6 ticks of 30 seconds).
    public static let cadence: TimeInterval = 180
    /// Extra time the fallback gives an app that refreshed last, before it takes over.
    public static let appGrace: TimeInterval = 60
    /// A fallback started by a timer slightly early still counts as on time.
    public static let earlyTolerance: TimeInterval = 20

    /// Who refreshed.
    public enum Source: String, Codable, Sendable, CaseIterable {
        case macApp = "mac-app"
        case linuxApp = "app"
        case background
        case command

        /// For people: "the Spillover app", "the background refresher".
        public var label: String {
            switch self {
            case .macApp, .linuxApp: return "the Spillover app"
            case .background: return "the background refresher"
            case .command: return "spillover usage --refresh"
            }
        }

        var isApp: Bool { self == .macApp || self == .linuxApp }
    }

    /// How one account's check went.
    public enum Outcome: String, Codable, Sendable {
        /// Claude was asked and limits came back.
        case refreshed
        /// No login to check with, or Claude said the login is gone.
        case signedOut = "signed-out"
        /// Claude said too many requests; tried again next time.
        case rateLimited = "rate-limited"
        /// Asked, but no limits came back (an API key account).
        case noReading = "no-reading"
        /// The Claude CLI is not installed here.
        case noClaude = "no-claude"
        /// Anything else (a timeout, a crash).
        case failed

        public var label: String {
            switch self {
            case .refreshed: return "refreshed"
            case .signedOut: return "signed out"
            case .rateLimited: return "rate limited"
            case .noReading: return "no limits reported"
            case .noClaude: return "Claude CLI not found"
            case .failed: return "check failed"
            }
        }
    }

    public struct AccountResult: Codable, Equatable, Sendable {
        public var outcome: Outcome
        public var at: Date
    }

    public struct Record: Codable, Equatable, Sendable {
        /// When the latest refresh started.
        public var at: Date
        public var by: Source
        /// The latest outcome per account id.
        public var accounts: [String: AccountResult]
    }

    public enum RunResult: Equatable {
        /// Refreshed now; the record as it stands after.
        case refreshed(Record)
        /// Someone refreshed recently enough: nothing was run.
        case skipped(Record)
        /// Another refresher is running right now: nothing was run.
        case busy
    }

    struct Busy: Error {}

    private let env: SBEnvironment
    private let runner: CommandRunning
    private let hasLogin: (Profile) -> Bool

    public init(env: SBEnvironment, runner: CommandRunning = SystemCommandRunner(), hasLogin: ((Profile) -> Bool)? = nil) {
        self.env = env
        self.runner = runner
        self.hasLogin = hasLogin ?? { profile in
            #if os(Linux)
            return CredentialFile.loginExists(at: CredentialFile.url(for: profile, paths: env.paths))
            #else
            return true
            #endif
        }
    }

    public var recordFile: URL { env.paths.usageDir.appendingPathComponent("refresh.json") }
    public var lockFile: URL { env.paths.usageDir.appendingPathComponent("refresh.lock") }

    // MARK: Record

    public func last() -> Record? {
        guard let data = try? Data(contentsOf: recordFile) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Record.self, from: data)
    }

    private func save(_ record: Record) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(record) else { return }
        try? SafeFS.ensureDir(env.paths.usageDir)
        try? SafeFS.writeAtomic(data, to: recordFile, mode: 0o600)
    }

    /// Whether the fallback should refresh now, given the last refresh.
    public static func isDue(last: Record?, now: Date) -> Bool {
        guard let last else { return true }
        let age = now.timeIntervalSince(last.at)
        if age < 0 { return age < -cadence }  // a clock set back a lot: start again
        let wait = last.by.isApp ? cadence + appGrace : cadence - earlyTolerance
        return age >= wait
    }

    // MARK: Refreshing

    /// Every account, one at a time, holding the lock. With `ifDue`, nothing runs when the last
    /// refresh is recent (checked again once the lock is held, in case one just finished).
    /// One account failing never stops the others.
    public func run(_ profiles: [Profile], by: Source, ifDue: Bool, now: () -> Date = Date.init) -> RunResult {
        if ifDue, let last = last(), !Self.isDue(last: last, now: now()) { return .skipped(last) }
        do {
            return try SafeFS.withLockOrFail(lockFile, busy: Busy()) {
                if ifDue, let last = last(), !Self.isDue(last: last, now: now()) { return .skipped(last) }
                let started = now()
                var record = Record(at: started, by: by, accounts: last()?.accounts ?? [:])
                // The start is recorded first, so a refresher that looks meanwhile waits.
                save(record)
                let ids = Set(profiles.map(\.id))
                record.accounts = record.accounts.filter { ids.contains($0.key) }
                for profile in profiles {
                    record.accounts[profile.id] = AccountResult(outcome: check(profile), at: now())
                }
                save(record)
                return .refreshed(record)
            }
        } catch {
            return .busy
        }
    }

    /// One account (the Linux app checks them one by one). Nil when another refresher holds the
    /// lock right now; that one records this account too.
    public func refreshOne(_ profile: Profile, by: Source, now: () -> Date = Date.init) -> Outcome? {
        try? SafeFS.withLockOrFail(lockFile, busy: Busy()) {
            var record = last() ?? Record(at: now(), by: by, accounts: [:])
            record.at = now()
            record.by = by
            save(record)
            let outcome = check(profile)
            record.accounts[profile.id] = AccountResult(outcome: outcome, at: now())
            save(record)
            return outcome
        }
    }

    /// Asks Claude for the account's limits (no message is sent) and records the reading.
    public func check(_ profile: Profile) -> Outcome {
        guard hasLogin(profile) else { return .signedOut }
        return AccountUsageFetcher(env: env, runner: runner).check(profile).outcome
    }

    // MARK: Words

    /// "2 min ago by the background refresher; 1 signed out (Work)".
    public static func summary(_ record: Record, names: [String: String], now: Date) -> String {
        var text = "\(relative(record.at, now: now)) by \(record.by.label)"
        let problems = Dictionary(grouping: record.accounts.filter { $0.value.outcome != .refreshed }, by: { $0.value.outcome })
        let parts = problems.keys.sorted { $0.rawValue < $1.rawValue }.map { outcome -> String in
            let who = problems[outcome]!.map { names[$0.key] ?? $0.key }.sorted().joined(separator: ", ")
            return "\(outcome.label): \(who)"
        }
        if !parts.isEmpty { text += "; " + parts.joined(separator: "; ") }
        return text
    }

    /// For logs: counts only, no account names.
    public static func logLine(_ result: RunResult, now: Date) -> String {
        switch result {
        case .busy:
            return "Another limits refresh is running; skipped."
        case .skipped(let record):
            return "Limits were refreshed \(relative(record.at, now: now)) by \(record.by.label); skipped."
        case .refreshed(let record):
            let counts = Dictionary(grouping: record.accounts.values, by: \.outcome).mapValues(\.count)
            let parts = counts.keys.sorted { $0.rawValue < $1.rawValue }.map { "\(counts[$0]!) \($0.label)" }
            return "Refreshed limits for \(record.accounts.count) account(s)" + (parts.isEmpty ? "." : ": " + parts.joined(separator: ", ") + ".")
        }
    }

    static func relative(_ date: Date, now: Date) -> String {
        let s = Int(now.timeIntervalSince(date))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600) h ago" }
        return "\(s / 86400) d ago"
    }
}
