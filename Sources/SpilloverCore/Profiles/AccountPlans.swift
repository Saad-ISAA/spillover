import Foundation

/// Which accounts belong to an organization (a Team or Enterprise plan), whose admins may be able
/// to read chats moved there. The only reader and writer of `plans.json`.
///
/// The plan comes from `claude auth status` (what Accounts and `profile logins` show), recorded
/// each time it is asked, together with the login it was asked for, so a later login in that
/// account does not inherit it. Until it has been asked, Claude's own record in the account's
/// state file (`oauthAccount.organizationType`, undocumented) is used.
public struct AccountPlans {
    struct Entry: Codable, Equatable {
        var plan: String
        /// `AccountIdentity` of the login the plan belongs to.
        var login: String?
    }

    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    private var file: URL { env.paths.root.appendingPathComponent("plans.json") }

    /// Notes the plan `claude auth status` reported for `profile`'s current login.
    public func record(_ status: AuthStatus, for profile: Profile) {
        guard status.loggedIn, let plan = status.subscriptionType, !plan.isEmpty else { return }
        let entry = Entry(plan: plan, login: AccountIdentity.current(profile, env: env))
        try? SafeFS.withLock(root: env.paths.root) {
            var all = load()
            guard all[profile.id] != entry else { return }
            all[profile.id] = entry
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try SafeFS.writeAtomic(try encoder.encode(all), to: file)
        }
    }

    /// True when the account's login belongs to an organization (Team or Enterprise).
    public func isOrganization(_ profile: Profile) -> Bool {
        let login = AccountIdentity.current(profile, env: env)
        if let entry = load()[profile.id], entry.login == login {
            return Self.isOrganizationPlan(entry.plan)
        }
        return ClaudeAccountState(env: env).organizationType(profile).map(Self.isOrganizationPlan) ?? false
    }

    /// Pure rule (tested): `team`, `enterprise` (and Claude's `claude_team`, `claude_enterprise`).
    static func isOrganizationPlan(_ plan: String) -> Bool {
        let p = plan.lowercased()
        return p.contains("team") || p.contains("enterprise")
    }

    private func load() -> [String: Entry] {
        guard SafeFS.trustProblem(file, name: "plans.json") == nil, let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }
}
