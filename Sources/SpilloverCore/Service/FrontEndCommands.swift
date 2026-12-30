import Foundation

/// The machine-readable reports and settings changes that desktop front ends use through the
/// `spillover` command (described in docs/state-json.md). The command only prints what these
/// return; the shapes, defaults and argument checks live here so they are tested once.
public struct FrontEndCommands {
    /// A wrong or missing argument: the text says how to call the command.
    public struct UsageError: Error, Equatable, LocalizedError {
        public let text: String
        public init(_ text: String) { self.text = text }
        public var errorDescription: String? { text }
    }

    public let service: AppService
    public var env: SBEnvironment { service.env }

    public init(service: AppService) {
        self.service = service
    }

    /// The encoder every front-end report is printed with: sorted keys, ISO 8601 dates.
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    // MARK: state

    /// `also`: folders to report on besides the ones the windows always show (a bot's, a space's).
    public func state(now: Date = Date(), also: [String] = []) -> StateReport {
        var env = self.env
        // Demo homes live in a temporary folder; their made-up chats are chats, not helpers.
        if DemoSessionsFile.isActive(env) { env.temporaryFolders = [] }
        return StateReport.build(env: env, now: now, sessions: DemoSessionsFile.load(env), also: also.filter { $0.hasPrefix("/") })
    }

    // MARK: usage

    public static let defaultUsageDays = 14

    /// Local token totals over `days` (clamped to 1...90), for every account or only `profileId`.
    public func usage(days: Int? = nil, profileId: String? = nil, now: Date = Date()) throws -> [UsageSummary] {
        let days = min(max(days ?? Self.defaultUsageDays, 1), 90)
        let since = Calendar.current.startOfDay(for: now).addingTimeInterval(-Double(days - 1) * 86400)
        let prices = PriceTable.load(env: env)
        var profiles = try service.allProfiles()
        if let only = profileId { profiles = profiles.filter { $0.id == only } }
        let scanner = LocalUsageScanner(env: env)
        return profiles.map { p in
            UsageSummary(
                profileId: p.id, report: scanner.scan(profile: p, since: since, prices: prices), days: days,
                pricesConfigured: !prices.models.isEmpty, now: now)
        }
    }

    /// `--days` as typed: a number, or a usage error.
    public static func days(_ text: String?) throws -> Int? {
        guard let text else { return nil }
        guard let n = Int(text) else { throw UsageError("spillover usage --json [--days 1-90] [--profile <id>]") }
        return n
    }

    // MARK: limits

    /// One account's limits check: whether it ran, and the reading it now has.
    public struct LimitsRow: Encodable, Equatable {
        public let profileId: String
        /// checked (Claude was asked), noLogin (nothing to check with), noReading (asked, but no
        /// limits came back: an API key account, or the Claude CLI is missing), signedOut,
        /// rateLimited, failed, or busy (another refresher is checking right now).
        public let outcome: String
        /// When the reading now on record was taken, if there is one.
        public let capturedAt: Date?
    }

    /// Asks Claude for the limits of every account with a login, or only `profileId`, one account
    /// at a time, the way the macOS app does. No message is sent and no login data is read.
    public func refreshLimits(profileId: String? = nil, by: LimitsRefresh.Source = .command) throws -> [LimitsRow] {
        try selected(profileId).map { p in
            guard service.hasSavedLogin(p) else {
                return LimitsRow(profileId: p.id, outcome: "noLogin", capturedAt: UsageStore(env: env).load(profileId: p.id)?.capturedAt)
            }
            let outcome = service.refreshLimits(p, by: by)
            let reading = UsageStore(env: env).load(profileId: p.id)
            let word: String
            switch outcome {
            case nil: word = "busy"
            case .refreshed?: word = "checked"
            case .signedOut?: word = "signedOut"
            case .rateLimited?: word = "rateLimited"
            case .noReading?, .noClaude?: word = "noReading"
            case .failed?: word = "failed"
            }
            return LimitsRow(profileId: p.id, outcome: word, capturedAt: reading?.capturedAt)
        }
    }

    /// Picks up limits Claude saved since the last look (a chat, the editor's usage panel)
    /// without running anything. Returns the ids of the accounts with a newer reading.
    public func followLimits() throws -> [String] {
        try service.allProfiles().filter { service.followLimits($0) }.map(\.id)
    }

    private func selected(_ profileId: String?) throws -> [Profile] {
        let all = try service.allProfiles()
        guard let only = profileId else { return all }
        let one = all.filter { $0.id == only }
        if one.isEmpty { throw ProfileError.notFound(only) }
        return one
    }

    // MARK: health

    public struct HealthRow: Encodable, Equatable {
        public let id: String
        public let title: String
        /// ok, warning, failure or info.
        public let status: String
        public let detail: String
    }

    public func health(includeKeychain: Bool = true) -> [HealthRow] {
        service.doctor(includeKeychain: includeKeychain).map {
            HealthRow(id: $0.id, title: $0.title, status: $0.status.rawValue, detail: $0.detail)
        }
    }

    // MARK: logins

    public struct LoginRow: Encodable, Equatable {
        public let profileId: String
        /// loggedIn, loggedOut or error.
        public let state: String
        public let email: String?
        public let plan: String?
        public let org: String?
        public let error: String?
        /// The login belongs to an organization (Team or Enterprise plan).
        public var organization: Bool? = nil
    }

    /// Asks the Claude CLI about every account's login (one process per account, in parallel).
    /// Emails are masked and error text is scrubbed.
    public func logins(profileId: String? = nil) throws -> [LoginRow] {
        var profiles = try service.allProfiles()
        if let only = profileId {
            profiles = profiles.filter { $0.id == only }
            if profiles.isEmpty { throw ProfileError.notFound(only) }
        }
        var rows = [LoginRow?](repeating: nil, count: profiles.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: profiles.count) { i in
            let p = profiles[i]
            let row: LoginRow
            switch service.authStatus(for: p) {
            case .success(let s) where s.loggedIn:
                row = LoginRow(
                    profileId: p.id, state: "loggedIn", email: s.email.map(Redaction.email), plan: s.planLabel,
                    org: s.orgName, error: nil,
                    organization: s.subscriptionType.map(AccountPlans.isOrganizationPlan) ?? false)
            case .success:
                row = LoginRow(profileId: p.id, state: "loggedOut", email: nil, plan: nil, org: nil, error: nil)
            case .failure(let e):
                row = LoginRow(
                    profileId: p.id, state: "error", email: nil, plan: nil, org: nil,
                    error: Redaction.scrub(e.localizedDescription))
            }
            lock.lock()
            rows[i] = row
            lock.unlock()
        }
        return rows.compactMap { $0 }
    }

    // MARK: sharing

    public struct SharingRow: Encodable, Equatable {
        public let item: String
        public let label: String
        /// absent, local or linked.
        public let state: String
        /// Present in the normal setup, so it can be linked.
        public let available: Bool
        /// Linked by default when a new account is added.
        public let suggested: Bool
    }

    public func sharing(profileId: String?) throws -> [SharingRow] {
        guard let id = profileId else { throw UsageError("spillover profile sharing <id> --json") }
        guard let p = try service.profiles.profile(id: id) else { throw ProfileError.notFound(id) }
        let sharing = ProfileSharing(env: env)
        return ProfileSharing.shareable.map { item in
            let state: String
            switch sharing.state(of: item, in: p) {
            case .absent: state = "absent"
            case .local: state = "local"
            case .linked: state = "linked"
            }
            return SharingRow(
                item: item, label: ProfileSharing.label(item), state: state,
                available: sharing.canShare(item, from: .builtInDefault()),
                suggested: ProfileSharing.suggested.contains(item))
        }
    }

    // MARK: route which

    public struct WhichRow: Encodable {
        public let folder: String
        public let resolution: StateReport.Resolved
        /// The accounts Auto is limited to in this folder; nil when it is not limited.
        public var autoAccounts: AutoAccounts? = nil
        /// The accounts the folder starts from when it goes to Auto; nil: every account.
        public var autoChoice: RouteStore.AutoChoice? = nil
    }

    // MARK: route list

    public struct RouteRow: Encodable {
        public let folder: String
        /// An account id, or `auto`.
        public let profileId: String
        /// The accounts Auto is limited to in this folder; nil when it is not limited.
        public let autoAccounts: AutoAccounts?
    }

    public func routeList() throws -> [RouteRow] {
        let resolver = Resolver(env: env)
        return try service.routes.routes().map {
            RouteRow(folder: $0.folder, profileId: $0.profileId, autoAccounts: resolver.autoAccounts(cwd: $0.folder))
        }
    }

    /// What `route set` was asked for.
    public struct RouteSet: Equatable, Sendable {
        public let folder: String
        public let account: String
        public let accounts: AutoAccountsChange
    }

    public static let routeSetUsage = "spillover route set <folder> <profile-id|auto> [--accounts <id,id,...>|all]"

    /// The words after `route set`. Anything it does not know is refused: a slip in `--accounts`
    /// must not leave a folder with every account.
    public func routeSet(_ words: [String]) throws -> RouteSet {
        var names: [String] = [], accounts: String?
        var rest = words[...]
        while let word = rest.popFirst() {
            if word == "--accounts" {
                guard let value = rest.popFirst(), !value.hasPrefix("--") else {
                    throw UsageError("--accounts needs account ids separated by commas, or all. usage: \(Self.routeSetUsage)")
                }
                accounts = value
            } else if word.hasPrefix("--accounts=") {
                accounts = String(word.dropFirst("--accounts=".count))
            } else if word.hasPrefix("--") {
                throw UsageError("route set has no option \(word). usage: \(Self.routeSetUsage)")
            } else {
                names.append(word)
            }
        }
        guard names.count >= 2 else { throw UsageError("usage: \(Self.routeSetUsage)") }
        guard names.count == 2 else {
            throw UsageError("Did not expect: \(names.dropFirst(2).joined(separator: " ")). Accounts for Auto go after --accounts, with commas and no spaces between them; a folder with spaces needs quotes. usage: \(Self.routeSetUsage)")
        }
        return RouteSet(folder: names[0], account: names[1], accounts: try chosen(accounts))
    }

    /// `--accounts`: `all` (or `*`), or account ids separated by commas. Not given keeps the
    /// folder's choice. An account made by an older version can have the id `all`: then the bare
    /// word is refused, and `all,` (as in a list) is that account.
    private func chosen(_ text: String?) throws -> AutoAccountsChange {
        guard let text = text?.trimmingCharacters(in: .whitespaces) else { return .keep }
        if text == "*" { return .all }
        if text == "all" {
            guard try !service.allProfiles().contains(where: { $0.id == "all" }) else {
                throw UsageError("An account has the id 'all'. Use --accounts '*' for every account, or --accounts all, (with the comma) for only that one.")
            }
            return .all
        }
        return .only(text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    /// Said after a `route` command: how to go back to the accounts the folder's Auto was limited
    /// to, when it is no longer. `route` and `choice` are the folder's from before.
    public func wayBack(on folder: String, route: Route?, choice: [String]?) throws -> String? {
        guard let choice, !choice.isEmpty else { return nil }
        let set = "spillover route set \"\(folder)\" auto"
        let after = try service.routes.choice(on: folder)
        if after == choice {
            guard try service.routes.route(on: folder)?.autoAccounts == nil else { return nil }
            return "Its chosen accounts for Auto are kept. To go back to them: \(set)"
        }
        let known = Set(try service.allProfiles().map(\.id))
        let left = choice.filter(known.contains)
        guard !left.isEmpty else { return nil }
        let was = route?.autoAccounts == nil ? "The folder also had chosen accounts for Auto" : "Auto was limited to chosen accounts here"
        return "\(was). To go back to them: \(set) --accounts \(AutoAccounts.list(left))"
    }

    public func which(folder: String) -> WhichRow {
        let routes = (try? service.routes.routes()) ?? []
        let explained = Resolver(env: env).explain(cwd: folder)
        return WhichRow(
            folder: folder,
            resolution: StateReport.resolved(
                explained.resolution, routes: routes, viaMainRepository: explained.viaMainRepository),
            autoAccounts: Resolver(env: env).autoAccounts(cwd: folder),
            autoChoice: (try? service.routes.autoChoice(for: folder)) ?? nil)
    }

    /// `route list` and `route which`: the chosen accounts that wait for their folder to be on Auto
    /// again (of `folder` only, if given), a sentence each.
    public func waitingChoices(on folder: String? = nil) throws -> [String] {
        let only = folder.flatMap { PathNormalizer.normalize($0, caseInsensitive: env.caseInsensitivePaths, home: env.home.path)?.key }
        return try service.routes.waitingChoices().filter {
            folder == nil || PathNormalizer.normalize($0.folder, caseInsensitive: env.caseInsensitivePaths)?.key == only
        }.map { "\($0.folder) keeps the accounts chosen for Auto, for when it is on Auto again: \($0.accounts.joined(separator: ", "))." }
    }

    /// Said after `route set <folder> auto` without `--accounts`: whose accounts the folder got.
    /// `start` is what `autoChoice` said before.
    public static func taken(_ start: RouteStore.AutoChoice, on folder: String) -> String {
        "\(start.note) For every account: spillover route set \"\(folder)\" auto --accounts all"
    }

    // MARK: policy

    /// Applies one `spillover policy <sub> ...` change (arguments after `policy`) and saves it.
    /// Returns the policy as saved; `show` (or no arguments) changes nothing.
    @discardableResult
    public func policy(_ arguments: [String]) throws -> AutoPolicy {
        let store = AutoPolicyStore(env: env)
        var policy = store.current()
        let sub = arguments.first ?? "show"
        let value = arguments.count > 1 ? arguments[1] : nil
        let ids = Set(try service.allProfiles().map(\.id))
        func onOff(_ v: String?) throws -> Bool {
            switch v {
            case "on", "true", "yes": return true
            case "off", "false", "no": return false
            default: throw UsageError("spillover policy \(sub) on|off")
            }
        }
        let capUsage = "spillover policy cap <profile-id> week|session <percent|none>"
        switch sub {
        case "show":
            return policy
        case "unassigned":
            switch value {
            case nil: throw UsageError("spillover policy unassigned default|auto|<profile-id>")
            case Profile.defaultID?: policy.unassigned = nil
            case Profile.autoID?: policy.unassigned = Profile.autoID
            case let id? where ids.contains(id): policy.unassigned = id
            case let id?: throw ProfileError.notFound(id)
            }
        case "threshold":
            guard let v = value.flatMap(Double.init), (50...100).contains(v) else {
                throw UsageError("spillover policy threshold <50-100>")
            }
            policy.threshold = v
        case "order":
            guard let v = value, !v.isEmpty else { throw UsageError("spillover policy order <id,id,...>") }
            let order = v.split(separator: ",").map(String.init)
            if let unknown = order.first(where: { !ids.contains($0) }) { throw ProfileError.notFound(unknown) }
            policy.order = order
        case "move-chats":
            policy.moveOpenChats = try onOff(value)
        case "resume-chats":
            policy.resumeChats = try onOff(value)
        case "herdr":
            policy.herdr = try onOff(value)
        case "org-moves":
            let usage = "spillover policy org-moves <profile-id> on|off"
            guard arguments.count == 3 else { throw UsageError(usage) }
            let id = arguments[1]
            guard ids.contains(id) else { throw ProfileError.notFound(id) }
            let allow: Bool
            switch arguments[2] {
            case "on", "true", "yes": allow = true
            case "off", "false", "no": allow = false
            default: throw UsageError(usage)
            }
            policy.organizationMoves.removeAll { $0 == id }
            if allow { policy.organizationMoves.append(id) }
        case "cap":
            guard arguments.count == 4 else { throw UsageError(capUsage) }
            let id = arguments[1], which = arguments[2], amount = arguments[3]
            guard ids.contains(id) else { throw ProfileError.notFound(id) }
            var cap = policy.caps[id] ?? AccountCap()
            let limit: Double?
            if amount == "none" {
                limit = nil
            } else {
                guard let v = Double(amount.replacingOccurrences(of: "%", with: "")), (1...100).contains(v) else {
                    throw UsageError("A cap is a percentage from 1 to 100, or none.")
                }
                limit = v
            }
            switch which {
            case "week": cap.sevenDay = limit
            case "session": cap.fiveHour = limit
            default: throw UsageError(capUsage)
            }
            policy.caps[id] = cap.isEmpty ? nil : cap
        default:
            throw UsageError("Unknown policy command '\(sub)'. See `spillover help`.")
        }
        try store.save(policy)
        return policy
    }
}
