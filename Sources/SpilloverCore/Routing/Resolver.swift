import Foundation

public struct Refusal: Error, Equatable, Sendable {
    public enum Code: String, Sendable {
        case routesCorrupt, routesInsecure, registryCorrupt
        case profileMissing, profileDirectoryMissing, badWorkingDirectory
        case autoPolicyCorrupt, autoPolicyInsecure, noAccounts
        /// A folder's Auto is limited to accounts of which none can be used.
        case noChosenAccounts
        /// A chat held by an account its folder's Auto does not use, with no chosen one it may move to.
        case chatOutsideAccounts
    }

    public let code: Code
    public let message: String
}

public enum Resolution: Equatable, Sendable {
    /// No route covers this folder (or nothing is assigned yet): leave the environment untouched.
    case unrouted
    /// `route.profileId` is `Profile.autoID` when the account was picked by the Auto policy.
    case routed(profile: Profile, route: Route)
    /// A route exists (or might exist) but cannot be honoured. Never fall back to another account.
    case refused(Refusal)
}

/// The ONE resolver: folder -> account. The VS Code wrapper, the `claude` shim, the CLI and the
/// app all call this; no other code decides which profile a folder gets.
public struct Resolver {
    private let env: SBEnvironment
    private let routeStore: RouteStore
    private let profileStore: ProfileStore
    private let name: AutoAccounts.Naming?

    /// `name`: how messages about a folder's chosen accounts name them; by default as the front
    /// ends show them, with an email masked.
    public init(env: SBEnvironment, name: AutoAccounts.Naming? = nil) {
        self.env = env
        self.name = name
        self.routeStore = RouteStore(env: env)
        self.profileStore = ProfileStore(env: env)
    }

    /// `preferring`: for Auto folders, the account that already holds the conversation being
    /// resumed (kept while it has room). `record: false` asks without remembering the choice as
    /// the folder's account (for looking ahead, not for a launch).
    public func resolve(cwd: String, preferring: String? = nil, record: Bool = true) -> Resolution {
        explain(cwd: cwd, preferring: preferring, record: record).resolution
    }

    /// `resolve`, also saying whether the route came through the folder's main repository (a
    /// git worktree without a route of its own).
    public func explain(cwd: String, preferring: String? = nil, record: Bool = true)
        -> (resolution: Resolution, viaMainRepository: Bool)
    {
        let routes: [Route]
        switch routeStore.load() {
        case .missing:
            return (unassigned(cwd, preferring: preferring, record: record), false)
        case .corrupt(let why):
            return (
                .refused(
                    Refusal(
                        code: .routesCorrupt,
                        message: "Routes file is unreadable (\(why)). Run `spillover doctor`.")), false
            )
        case .insecure(let why):
            return (
                .refused(
                    Refusal(
                        code: .routesInsecure,
                        message: "Refusing to trust routes: \(why). Run `spillover doctor`.")), false
            )
        case .loaded(let loaded):
            routes = loaded
        }
        if routes.isEmpty { return (unassigned(cwd, preferring: preferring, record: record), false) }

        guard
            let path = PathNormalizer.normalize(
                cwd, caseInsensitive: env.caseInsensitivePaths, home: env.home.path)
        else {
            return (
                .refused(Refusal(code: .badWorkingDirectory, message: "Cannot interpret working directory.")), false
            )
        }

        let table = RouteTable(routes: routes, caseInsensitive: env.caseInsensitivePaths)
        guard let found = table.nearest(path) else {
            return (unassigned(cwd, preferring: preferring, record: record), false)
        }
        return (resolve(found.route, preferring: preferring, record: record), found.viaMainRepository)
    }

    /// The accounts Auto is limited to in `cwd` and how they are now; nil when it is not limited there.
    public func autoAccounts(cwd: String, now: Date = Date()) -> AutoAccounts? {
        guard let route = route(covering: cwd), route.autoAccounts != nil,
            case .loaded(let policy) = AutoPolicyStore(env: env).load(), let profiles = try? profileStore.all()
        else { return nil }
        let store = UsageStore(env: env)
        var snapshots: [String: UsageSnapshot] = [:]
        for p in profiles { snapshots[p.id] = store.load(profileId: p.id) }
        return AutoAccounts.report(for: route, policy: policy, profiles: profiles, snapshots: snapshots, env: env, now: now, name: name)
    }

    /// False when Auto is limited in `cwd` to accounts without this one, or the routes can't be read.
    public func allowsAuto(_ profileId: String, in cwd: String) -> Bool {
        switch routeStore.load() {
        case .missing: return true
        case .corrupt, .insecure: return false
        case .loaded: return route(covering: cwd)?.autoAccounts?.contains(profileId) ?? true
        }
    }

    private func route(covering cwd: String) -> Route? {
        guard case .loaded(let routes) = routeStore.load(),
            let path = PathNormalizer.normalize(cwd, caseInsensitive: env.caseInsensitivePaths, home: env.home.path)
        else { return nil }
        return RouteTable(routes: routes, caseInsensitive: env.caseInsensitivePaths).nearest(path)?.route
    }

    /// A folder without an assignment uses what the user chose for such folders
    /// (`AutoPolicy.unassigned`): the normal login (the default, environment untouched), Auto, or
    /// an account. A choice that cannot be honoured (an account removed since, say) falls back to
    /// the normal login rather than refusing every unassigned folder.
    private func unassigned(_ cwd: String, preferring: String?, record: Bool) -> Resolution {
        guard let target = AutoPolicyStore(env: env).current().unassigned,
            let path = PathNormalizer.normalize(cwd, caseInsensitive: env.caseInsensitivePaths, home: env.home.path)
        else { return .unrouted }
        let resolution = resolve(Route(folder: path.display, profileId: target), preferring: preferring, record: record)
        if case .refused = resolution { return .unrouted }
        return resolution
    }

    private func resolve(_ route: Route, preferring: String?, record: Bool) -> Resolution {
        let profile: Profile
        do {
            if route.profileId == Profile.autoID {
                switch chooseAuto(route, preferring: preferring, record: record) {
                case .success(let p): profile = p
                case .failure(let refusal): return .refused(refusal)
                }
            } else {
                guard let found = try profileStore.profile(id: route.profileId) else {
                    return .refused(
                        Refusal(
                            code: .profileMissing,
                            message:
                                "\(route.folder) is assigned to profile '\(route.profileId)', which no longer exists."
                        ))
                }
                profile = found
            }
        } catch {
            return .refused(
                Refusal(
                    code: .registryCorrupt,
                    message: "Profile registry is unreadable: \(error.localizedDescription)"))
        }

        if let dir = profile.configDir {
            var isDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) || !isDir.boolValue {
                return .refused(
                    Refusal(
                        code: .profileDirectoryMissing,
                        message: "Profile '\(profile.id)' directory is missing: \(dir)"))
            }
        }
        return .routed(profile: profile, route: route)
    }

    /// Auto folders: the policy picks among the registered accounts, or the ones the folder is
    /// limited to, using their latest limits. Never an account outside that limit.
    private func chooseAuto(_ route: Route, preferring: String?, record: Bool) -> Result<Profile, Refusal> {
        let policy: AutoPolicy
        switch AutoPolicyStore(env: env).load() {
        case .loaded(let p): policy = p
        case .corrupt(let why):
            return .failure(Refusal(code: .autoPolicyCorrupt, message: "Auto settings are unreadable (\(why)). Run `spillover doctor`."))
        case .insecure(let why):
            return .failure(Refusal(code: .autoPolicyInsecure, message: "Refusing to trust Auto settings: \(why)."))
        }
        let profiles: [Profile]
        do { profiles = try profileStore.all() } catch {
            return .failure(Refusal(code: .registryCorrupt, message: "Profile registry is unreadable: \(error.localizedDescription)"))
        }
        let store = UsageStore(env: env)
        var snapshots: [String: UsageSnapshot] = [:]
        for p in profiles { snapshots[p.id] = store.load(profileId: p.id) }
        let limited = AutoAccounts.report(for: route, policy: policy, profiles: profiles, snapshots: snapshots, env: env, name: name)
        var eligible = profiles
        if let limited {
            let usable = Set(limited.usable.map(\.id))
            guard !usable.isEmpty else { return .failure(Refusal(code: .noChosenAccounts, message: limited.noneUsable)) }
            eligible = profiles.filter { usable.contains($0.id) }
        }
        let choices = AutoChoices(env: env)
        // Only a resumed conversation can move (with its history) into an organization account.
        let plans = AccountPlans(env: env)
        let organizations = preferring == nil ? [] : Set(profiles.filter { plans.isOrganization($0) }.map(\.id))
        guard
            let chosen = policy.choose(
                profiles: eligible, snapshots: snapshots, preferring: preferring, current: choices.current(folder: route.folder),
                organizations: organizations)
        else {
            if let limited, let preferring {
                let holder = name?(preferring) ?? profiles.first { $0.id == preferring }.map(Delegates.ClaudeAccounts.shown) ?? "'\(preferring)'"
                return .failure(Refusal(code: .chatOutsideAccounts, message: limited.cannotContinue(holder: preferring, name: holder)))
            }
            return .failure(Refusal(code: .noAccounts, message: "No usable account for Auto (none logged in?). Run `spillover doctor`."))
        }
        if record { choices.record(folder: route.folder, profileId: chosen.id) }
        return .success(chosen)
    }
}
