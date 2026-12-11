import Foundation

/// Remembers which Claude login each account held, and keeps a warning when an account starts
/// holding another one, until the user says the new login is right. A sign-in from a panel or a
/// terminal uses whatever account the browser is signed in to, so an account can quietly end up
/// on the wrong login; this makes that visible. The only reader and writer of `logins-seen.json`.
/// Holds a login's fingerprint (`AccountIdentity`), masked email and organization name: no token
/// or credential is read or kept.
public struct LoginWatch {
    public struct Login: Codable, Equatable, Sendable {
        public let fingerprint: String
        /// Masked (`Redaction.email`).
        public let email: String?
        public let organization: String?
    }

    public struct Change: Codable, Equatable, Sendable {
        public let profileId: String
        public let from: Login
        public let to: Login
        public let at: Date
    }

    struct Store: Codable, Equatable {
        var seen: [String: Login] = [:]
        var changes: [Change] = []
    }

    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    private var file: URL { env.paths.root.appendingPathComponent("logins-seen.json") }

    /// The login in `profile`'s state file, or nil when it has none.
    public func current(_ profile: Profile) -> Login? {
        let state = AccountUsageFetcher(env: env).stateFile(for: profile)
        guard let data = try? Data(contentsOf: state) else { return nil }
        return Self.login(stateFile: data)
    }

    /// Notes each account's login now and returns the changes still waiting for the user, for
    /// accounts that still exist. Writes only when something is new.
    @discardableResult
    public func observe(_ profiles: [Profile], now: Date = Date()) -> [Change] {
        var found: [String: Login] = [:]
        for p in profiles { if let l = current(p) { found[p.id] = l } }
        let ids = Set(profiles.map(\.id))
        guard FileManager.default.fileExists(atPath: env.paths.root.path) else { return [] }
        let result = try? SafeFS.withLock(root: env.paths.root) { () -> [Change] in
            let before = load()
            let after = Self.step(before, found: found, now: now)
            if after != before { try save(after) }
            return after.changes
        }
        return (result ?? pending()).filter { ids.contains($0.profileId) }
    }

    /// Changes still waiting for the user (read-only).
    public func pending() -> [Change] { load().changes }

    /// The user says `profileId`'s new login is right. False when there was nothing to dismiss.
    @discardableResult
    public func dismiss(_ profileId: String) throws -> Bool {
        try SafeFS.withLock(root: env.paths.root) {
            var store = load()
            let count = store.changes.count
            store.changes.removeAll { $0.profileId == profileId }
            guard store.changes.count != count else { return false }
            try save(store)
            return true
        }
    }

    /// Pure rule (tested). A first look only records the login. A different fingerprint adds a
    /// change, keeping the login the account held before the first unconfirmed change; going back
    /// to that login clears it. An account with no login keeps what was last seen.
    static func step(_ store: Store, found: [String: Login], now: Date) -> Store {
        var out = store
        for (id, login) in found.sorted(by: { $0.key < $1.key }) {
            defer { out.seen[id] = login }
            guard let seen = out.seen[id], seen.fingerprint != login.fingerprint else { continue }
            let open = out.changes.first { $0.profileId == id }
            out.changes.removeAll { $0.profileId == id }
            let from = open?.from ?? seen
            if from.fingerprint != login.fingerprint {
                out.changes.append(Change(profileId: id, from: from, to: login, at: now))
            }
        }
        return out
    }

    /// Pure rule (tested): fingerprint, masked email and organization from a state file.
    static func login(stateFile data: Data) -> Login? {
        guard let fingerprint = AccountIdentity.fingerprint(stateFile: data),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let account = obj["oauthAccount"] as? [String: Any]
        else { return nil }
        let email = (account["emailAddress"] as? String).flatMap { $0.isEmpty ? nil : Redaction.email($0) }
        let org = (account["organizationName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Login(fingerprint: fingerprint, email: email, organization: org)
    }

    private func load() -> Store {
        guard SafeFS.trustProblem(file, name: "logins-seen.json") == nil, let data = try? Data(contentsOf: file) else { return Store() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Store.self, from: data)) ?? Store()
    }

    private func save(_ store: Store) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try SafeFS.writeAtomic(try encoder.encode(store), to: file)
    }
}

extension LoginWatch.Login {
    /// "j***@example.com (Acme)" for messages.
    public var label: String {
        let who = email ?? "another login"
        guard let organization else { return who }
        return "\(who) (\(organization))"
    }
}
