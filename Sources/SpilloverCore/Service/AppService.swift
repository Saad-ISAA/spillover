import Foundation

public enum ServiceError: Error, LocalizedError, Equatable {
    case profileInUse(String, folders: [String])

    public var errorDescription: String? {
        switch self {
        case .profileInUse(let id, let folders):
            return "Profile '\(id)' is assigned to \(folders.count) folder(s): \(folders.joined(separator: ", ")). Unassign them first or remove with --unassign."
        }
    }
}

/// The operations the CLI and the menu bar app share. Thin orchestration over the registries;
/// rules that span two registries (a profile in use cannot vanish) live here.
public final class AppService {
    public let env: SBEnvironment
    public let profiles: ProfileStore
    public let routes: RouteStore
    private let runner: CommandRunning

    public init(env: SBEnvironment, runner: CommandRunning = SystemCommandRunner()) {
        self.env = env
        self.runner = runner
        self.profiles = ProfileStore(env: env)
        self.routes = RouteStore(env: env)
    }

    // MARK: Profiles

    public func allProfiles() throws -> [Profile] { try profiles.all() }

    public func removeProfile(id: String, unassign: Bool, deleteDirectory: Bool) throws {
        let using = try routes.routes(referencing: id)
        if !using.isEmpty {
            guard unassign else { throw ServiceError.profileInUse(id, folders: using.map(\.folder)) }
            try routes.removeAll(referencing: id)
        }
        try profiles.remove(id: id, deleteDirectory: deleteDirectory)
    }

    public func authStatus(for profile: Profile) -> Result<AuthStatus, ClaudeCLIError> {
        ClaudeCLI(env: env, runner: runner).authStatus(for: profile)
    }

    public func openLoginTerminal(for profile: Profile) throws {
        guard let claude = ClaudeCLI(env: env, runner: runner).claudePath() else {
            throw ClaudeCLIError.claudeNotFound
        }
        try TerminalLauncher(env: env, runner: runner).openLogin(profile: profile, claudePath: claude)
    }

    // MARK: Routes

    /// Switching a folder to Auto keeps it on the account it uses now: Auto starts from there and
    /// moves on only once that account is full, so open chats stay where they are. `accounts`
    /// limits Auto there; an account outside the limit is not kept.
    @discardableResult
    public func assign(folder: String, to profileId: String, accounts: AutoAccountsChange = .keep) throws -> Route {
        let ids = Set(try profiles.all().map(\.id)).union([Profile.autoID])
        var keep: String?
        if profileId == Profile.autoID {
            switch resolve(folder: folder) {
            case .routed(let p, let route) where route.profileId != Profile.autoID: keep = p.id
            case .unrouted: keep = Profile.defaultID
            default: break
            }
        }
        let route = try routes.set(folder: folder, profileId: profileId, knownProfileIDs: ids, accounts: accounts)
        let choices = AutoChoices(env: env)
        if let limit = route.autoAccounts, let account = keep ?? choices.current(folder: route.folder), !limit.contains(account) {
            choices.forget(folder: route.folder)
        } else if let keep {
            choices.record(folder: route.folder, profileId: keep)
        }
        return route
    }

    public func unassign(folder: String) throws {
        try routes.remove(folder: folder)
    }

    public func resolve(folder: String) -> Resolution {
        Resolver(env: env).resolve(cwd: folder)
    }

    // MARK: Editors

    /// Open a folder in an editor. Which account its Claude sessions use is decided by routes.
    public func open(folder: String, in editor: Editor = .code) throws {
        #if os(Linux)
        // No `open -a` on Linux: start the editor's own launcher from PATH.
        let found = (env.processEnv["PATH"] ?? "").split(separator: ":")
            .map { (String($0) as NSString).appendingPathComponent(editor.commandName) }
            .first { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) }
        guard let launcher = found else {
            throw SafeFS.Failure(description: "could not open \(editor.displayName): `\(editor.commandName)` is not on PATH")
        }
        let result = runner.run(launcher, [folder], env: nil, timeout: 15)
        #else
        let result = runner.run(
            "/usr/bin/open", ["-a", editor.applicationName, folder], env: nil, timeout: 15)
        #endif
        guard result.succeeded else {
            throw SafeFS.Failure(description: "could not open \(editor.displayName): \(result.stderr)")
        }
    }

    // MARK: Usage

    /// Refresh plan usage for every account, one at a time, the way the apps do, and record when
    /// and by what (`LimitsRefresh`). An account without a saved login is recorded as signed out
    /// without running anything. With `ifDue`, nothing runs when someone refreshed recently.
    @discardableResult
    public func refreshUsage(by: LimitsRefresh.Source = .command, ifDue: Bool = false) -> LimitsRefresh.RunResult {
        LimitsRefresh(env: env, runner: runner, hasLogin: hasSavedLogin).run((try? profiles.all()) ?? [], by: by, ifDue: ifDue)
    }

    /// One account's limits, recorded as a refresh by `by`. Nil when another refresher is
    /// running right now (it covers this account too).
    public func refreshLimits(_ profile: Profile, by: LimitsRefresh.Source) -> LimitsRefresh.Outcome? {
        LimitsRefresh(env: env, runner: runner, hasLogin: hasSavedLogin).refreshOne(profile, by: by)
    }

    /// Whether the account has a login to check limits with. On Linux the login is a file whose
    /// existence is enough (it is never read); elsewhere the check itself finds out.
    public func hasSavedLogin(_ profile: Profile) -> Bool {
        #if os(Linux)
        return CredentialFile.loginExists(at: CredentialFile.url(for: profile, paths: env.paths))
        #else
        return true
        #endif
    }

    /// Asks Claude for one account's limits (no message is sent) and records the reading.
    @discardableResult
    public func refreshLimits(_ profile: Profile) -> UsageSnapshot? {
        AccountUsageFetcher(env: env, runner: runner).refresh(profile)
    }

    /// Records limits Claude saved for the account since the last look, without running
    /// anything. True when a newer reading was recorded.
    @discardableResult
    public func followLimits(_ profile: Profile) -> Bool {
        AccountUsageFetcher(env: env, runner: runner).follow(profile)
    }

    public func usageSnapshots() -> [String: UsageSnapshot] {
        let store = UsageStore(env: env)
        var out: [String: UsageSnapshot] = [:]
        for p in (try? profiles.all()) ?? [] {
            if let s = store.load(profileId: p.id) { out[p.id] = s }
        }
        return out
    }

    public func usageHistory() -> [String: [UsagePoint]] {
        let history = UsageHistory(env: env)
        var out: [String: [UsagePoint]] = [:]
        for p in (try? profiles.all()) ?? [] {
            let points = history.load(profileId: p.id)
            if !points.isEmpty { out[p.id] = points }
        }
        return out
    }

    // MARK: Health

    public func doctor(includeKeychain: Bool = true) -> [HealthCheck] {
        Doctor(env: env, keychain: includeKeychain ? KeychainProbe(runner: runner) : nil).run()
    }
}
