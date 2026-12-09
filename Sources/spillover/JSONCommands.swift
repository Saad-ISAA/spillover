import Foundation
import SpilloverCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Machine-readable commands for desktop front ends (documented in docs/state-json.md), plus the
/// small settings commands their buttons call. Every decision stays in the core library; these
/// only read it out or pass a choice in.
extension Commands {
    // MARK: state

    func state(_ args: Args) throws {
        var env = self.env
        // Demo homes live in a temporary folder; their made-up chats are chats, not helpers.
        if DemoSessionsFile.isActive(env) { env.temporaryFolders = [] }
        try Out.json(StateReport.build(env: env, sessions: DemoSessionsFile.load(env)))
    }

    // MARK: usage --json

    func usageJSON(_ args: Args) throws {
        let days = min(max(Int(args.option("days") ?? "14") ?? 14, 1), 90)
        let since = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-Double(days - 1) * 86400)
        let prices = PriceTable.load(env: env)
        var profiles = try service.allProfiles()
        if let only = args.option("profile") { profiles = profiles.filter { $0.id == only } }
        let scanner = LocalUsageScanner(env: env)
        let out = profiles.map { p in
            UsageSummary(
                profileId: p.id, report: scanner.scan(profile: p, since: since, prices: prices), days: days,
                pricesConfigured: !prices.models.isEmpty)
        }
        try Out.json(out)
    }

    // MARK: doctor --json

    func doctorJSON(_ args: Args) throws {
        struct Row: Encodable {
            let id: String
            let title: String
            let status: String
            let detail: String
        }
        try Out.json(
            service.doctor(includeKeychain: !args.flag("no-keychain")).map {
                Row(id: $0.id, title: $0.title, status: $0.status.rawValue, detail: $0.detail)
            })
    }

    // MARK: profile logins / sharing

    /// Asks the Claude CLI about every account's login (starts one process per account). Emails
    /// are masked.
    func logins(_ args: Args) throws {
        struct Row: Encodable {
            let profileId: String
            /// loggedIn, loggedOut or error.
            let state: String
            let email: String?
            let plan: String?
            let org: String?
            let error: String?
        }
        var profiles = try service.allProfiles()
        if let only = args.positional(2) { profiles = profiles.filter { $0.id == only } }
        var rows = [Row?](repeating: nil, count: profiles.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: profiles.count) { i in
            let p = profiles[i]
            let row: Row
            switch service.authStatus(for: p) {
            case .success(let s) where s.loggedIn:
                row = Row(
                    profileId: p.id, state: "loggedIn", email: s.email.map(Redaction.email), plan: s.planLabel,
                    org: s.orgName, error: nil)
            case .success:
                row = Row(profileId: p.id, state: "loggedOut", email: nil, plan: nil, org: nil, error: nil)
            case .failure(let e):
                row = Row(
                    profileId: p.id, state: "error", email: nil, plan: nil, org: nil,
                    error: Redaction.scrub(e.localizedDescription))
            }
            lock.lock()
            rows[i] = row
            lock.unlock()
        }
        try Out.json(rows.compactMap { $0 })
    }

    func sharing(_ args: Args) throws {
        struct Row: Encodable {
            let item: String
            let label: String
            /// absent, local or linked.
            let state: String
            /// Present in the normal setup, so it can be linked.
            let available: Bool
            /// Linked by default when a new account is added.
            let suggested: Bool
        }
        guard let id = args.positional(2), let p = try service.profiles.profile(id: id) else {
            throw CLIError.usage("spillover profile sharing <id> --json")
        }
        let sharing = ProfileSharing(env: env)
        try Out.json(
            ProfileSharing.shareable.map { item in
                let state: String
                switch sharing.state(of: item, in: p) {
                case .absent: state = "absent"
                case .local: state = "local"
                case .linked: state = "linked"
                }
                return Row(
                    item: item, label: ProfileSharing.label(item), state: state,
                    available: sharing.canShare(item, from: .builtInDefault()),
                    suggested: ProfileSharing.suggested.contains(item))
            })
    }

    // MARK: route which --json

    func whichJSON(folder: String) throws {
        let routes = (try? service.routes.routes()) ?? []
        struct Row: Encodable {
            let folder: String
            let resolution: StateReport.Resolved
        }
        try Out.json(Row(folder: folder, resolution: StateReport.resolved(service.resolve(folder: folder), routes: routes)))
    }

    // MARK: policy

    /// Auto and per-account settings: what unassigned folders use, the Auto threshold and order,
    /// moving and resuming chats, and the caps past which an account is not used.
    func policy(_ args: Args) throws {
        let store = AutoPolicyStore(env: env)
        var policy = store.current()
        let sub = args.positional(1) ?? "show"
        let value = args.positional(2)
        let ids = Set(try service.allProfiles().map(\.id))
        func onOff(_ v: String?) throws -> Bool {
            switch v {
            case "on", "true", "yes": return true
            case "off", "false", "no": return false
            default: throw CLIError.usage("spillover policy \(sub) on|off")
            }
        }
        switch sub {
        case "show":
            try Out.json(policy)
            return
        case "unassigned":
            switch value {
            case nil: throw CLIError.usage("spillover policy unassigned default|auto|<profile-id>")
            case Profile.defaultID?: policy.unassigned = nil
            case Profile.autoID?: policy.unassigned = Profile.autoID
            case let id? where ids.contains(id): policy.unassigned = id
            case let id?: throw ProfileError.notFound(id)
            }
        case "threshold":
            guard let v = value.flatMap(Double.init), (50...100).contains(v) else {
                throw CLIError.usage("spillover policy threshold <50-100>")
            }
            policy.threshold = v
        case "order":
            guard let v = value else { throw CLIError.usage("spillover policy order <id,id,...>") }
            let order = v.split(separator: ",").map(String.init)
            if let unknown = order.first(where: { !ids.contains($0) }) { throw ProfileError.notFound(unknown) }
            policy.order = order
        case "move-chats":
            policy.moveOpenChats = try onOff(value)
        case "resume-chats":
            policy.resumeChats = try onOff(value)
        case "cap":
            guard let id = value, let which = args.positional(3), let amount = args.positional(4) else {
                throw CLIError.usage("spillover policy cap <profile-id> week|session <percent|none>")
            }
            guard ids.contains(id) else { throw ProfileError.notFound(id) }
            var cap = policy.caps[id] ?? AccountCap()
            let limit: Double?
            if amount == "none" { limit = nil } else {
                guard let v = Double(amount.replacingOccurrences(of: "%", with: "")), (1...100).contains(v) else {
                    throw CLIError.usage("A cap is a percentage from 1 to 100, or none.")
                }
                limit = v
            }
            switch which {
            case "week": cap.sevenDay = limit
            case "session": cap.fiveHour = limit
            default: throw CLIError.usage("spillover policy cap <profile-id> week|session <percent|none>")
            }
            policy.caps[id] = cap.isEmpty ? nil : cap
        default:
            throw CLIError.usage("Unknown policy command '\(sub)'. See `spillover help`.")
        }
        try store.save(policy)
        Out.line("Saved.")
    }

    // MARK: shell

    /// Replaces this process with a login shell on the account, in `folder` (default: home).
    /// Front ends open it in a terminal window.
    func shell(_ args: Args) throws {
        guard let id = args.positional(1), let p = try service.profiles.profile(id: id) else {
            throw CLIError.usage("spillover shell <profile-id> [folder]")
        }
        let folder = args.positional(2) ?? env.home.path
        guard FileManager.default.changeCurrentDirectoryPath(folder) else {
            throw CLIError.failed("cannot open folder \(folder)")
        }
        let vars = ProfileEnvironment.apply(p, to: env.processEnv)
        if vars[ProfileEnvironment.configDirKey] == nil { unsetenv(ProfileEnvironment.configDirKey) }
        for key in [ProfileEnvironment.configDirKey, ProfileEnvironment.profileKey] {
            if let v = vars[key] { setenv(key, v, 1) }
        }
        let sh = env.processEnv["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/sh"
        Out.line("Shell on \(p.displayName) [\(p.id)]. Claude started here uses this account.")
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(sh), strdup("-l"), nil]
        execv(sh, argv)
        throw CLIError.failed("could not start \(sh)")
    }
}
