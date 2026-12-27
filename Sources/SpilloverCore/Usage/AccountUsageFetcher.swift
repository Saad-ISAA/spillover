import Foundation

/// Reads an account's plan limits the way Claude Code's `/usage` does, without sending a message.
///
/// `claude -p /usage` is a local command: it makes no model request (zero turns, zero tokens). The
/// CLI asks Anthropic for the account's usage with its own login and caches the answer in the
/// account's state file (`.claude.json`, key `cachedUsageUtilization`). Spillover then reads only
/// that cache's percentages and reset times; login data never passes through Spillover.
public struct AccountUsageFetcher {
    public static let cacheKey = "cachedUsageUtilization"

    /// The check needs no MCP server, so it starts none. Started from the app, Claude would launch
    /// every configured server with the app's bare PATH; servers that need node, npx or bun fail
    /// there, and Claude records those failures in a cache every session reads, so real chats then
    /// skip the servers for a while.
    public static let arguments = [
        "-p", "/usage", "--output-format", "json", "--no-session-persistence",
        "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
    ]

    private let env: SBEnvironment
    private let runner: CommandRunning

    public init(env: SBEnvironment, runner: CommandRunning = SystemCommandRunner()) {
        self.env = env
        self.runner = runner
    }

    /// Asks the CLI to refresh the account's usage, then records it. Returns the snapshot, or nil
    /// when the account has no usage to report (not logged in, API key accounts, CLI missing).
    @discardableResult
    public func refresh(_ profile: Profile) -> UsageSnapshot? {
        check(profile).snapshot
    }

    /// `refresh`, and how the check went (`LimitsRefresh.Outcome`). Claude's output is only
    /// looked at for a few words that tell a lost login or too many requests apart; none of it
    /// is kept or returned.
    public func check(_ profile: Profile) -> (outcome: LimitsRefresh.Outcome, snapshot: UsageSnapshot?) {
        var outcome = LimitsRefresh.Outcome.noClaude
        if let claude = ClaudeCLI(env: env, runner: runner).claudePath() {
            // A private working folder, and no saved session, so the check leaves no history.
            let folder = env.paths.tmpDir.appendingPathComponent("usage-check", isDirectory: true)
            try? SafeFS.ensureDir(env.paths.tmpDir)
            try? SafeFS.ensureDir(folder)
            let result = runner.run(
                claude, Self.arguments,
                env: ProfileEnvironment.apply(profile, to: env.processEnv), timeout: 45, stdin: nil,
                directory: folder)
            outcome = Self.classify(result)
        }
        guard let snapshot = cached(profile) else {
            return (outcome == .refreshed ? .noReading : outcome, nil)
        }
        let kept = record(snapshot, login: AccountIdentity.current(profile, env: env)) ? snapshot : UsageStore(env: env).load(profileId: profile.id)
        return (outcome, kept)
    }

    /// How a `/usage` check ended. A clean exit counts as refreshed unless Claude reported an
    /// error in its JSON answer.
    static func classify(_ result: CommandResult) -> LimitsRefresh.Outcome {
        if result.timedOut { return .failed }
        var reportedError = !result.succeeded
        var text = result.stderr
        if let data = result.stdout.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if json["is_error"] as? Bool == true { reportedError = true }
            if let answer = json["result"] as? String { text += "\n" + answer }
        } else {
            text += "\n" + result.stdout
        }
        guard reportedError else { return .refreshed }
        let lower = text.lowercased()
        let rateLimited = ["rate limit", "rate_limit", "too many requests", "overloaded"].contains { lower.contains($0) }
            || lower.range(of: #"\b429\b"#, options: .regularExpression) != nil
        if rateLimited { return .rateLimited }
        let signedOut = ["not logged in", "/login", "invalid api key", "oauth token", "authentication", "unauthorized", "log in"].contains { lower.contains($0) }
            || lower.range(of: #"\b401\b"#, options: .regularExpression) != nil
        return signedOut ? .signedOut : .failed
    }

    /// Picks up usage Claude saved for the account since Spillover last looked (the editor's usage
    /// panel, a `/usage` in a chat, another check), without running anything. True when a newer
    /// reading was recorded.
    @discardableResult
    public func follow(_ profile: Profile) -> Bool {
        guard let snapshot = cached(profile) else { return false }
        return record(snapshot, login: AccountIdentity.current(profile, env: env))
    }

    /// Keeps the newer reading: one from a chat (statusline) can be newer than Claude's cache.
    /// A reading of another login than the stored one replaces it whatever its time, and starts
    /// the history again (the old points belong to that other login).
    func record(_ reading: UsageSnapshot, login: String?) -> Bool {
        var snapshot = reading
        snapshot.account = login ?? reading.account
        let store = UsageStore(env: env)
        let history = UsageHistory(env: env)
        if let current = store.load(profileId: snapshot.profileId) {
            if current.isFromAnotherLogin(than: snapshot.account) {
                history.clear(profileId: snapshot.profileId)
            } else if current.capturedAt >= snapshot.capturedAt {
                return false
            }
        }
        try? store.save(snapshot)
        try? history.record(snapshot)
        return true
    }

    /// The account's state file: `<config dir>/.claude.json`, or `~/.claude.json` for Default.
    public func stateFile(for profile: Profile) -> URL {
        ClaudeAccountState(env: env).stateFile(for: profile)
    }

    /// The usage the CLI last cached for this account, without running anything.
    public func cached(_ profile: Profile) -> UsageSnapshot? {
        guard let data = try? Data(contentsOf: stateFile(for: profile)) else { return nil }
        return Self.parse(stateFile: data, profileId: profile.id)
    }

    /// Only the usage cache is read from the state file; nothing else in it is kept. A cache made
    /// for another login than the one the file now holds (the account was logged in to another
    /// login since; the cache names its own `accountUuid`) is not this login's usage and is ignored.
    public static func parse(stateFile data: Data, profileId: String) -> UsageSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let cache = root[cacheKey] as? [String: Any],
            let fetchedMs = (cache["fetchedAtMs"] as? NSNumber)?.doubleValue,
            let utilization = cache["utilization"] as? [String: Any]
        else { return nil }
        let login = (root["oauthAccount"] as? [String: Any])?["accountUuid"] as? String
        if let owner = cache["accountUuid"] as? String, let login, owner != login { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        var windows: [UsageWindow] = []
        for kind in [UsageWindow.Kind.fiveHour, .sevenDay] {
            guard let w = utilization[kind.rawValue] as? [String: Any],
                let used = (w["utilization"] as? NSNumber)?.doubleValue,
                let resets = w["resets_at"] as? String,
                let resetsAt = iso.date(from: resets) ?? plain.date(from: resets)
            else { continue }
            windows.append(UsageWindow(kind: kind, usedPercentage: used, resetsAt: resetsAt))
        }
        guard !windows.isEmpty else { return nil }
        return UsageSnapshot(
            profileId: profileId, capturedAt: Date(timeIntervalSince1970: fetchedMs / 1000), windows: windows)
    }
}
