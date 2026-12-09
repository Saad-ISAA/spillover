import Foundation

/// What an account's state file (`<config dir>/.claude.json`, `~/.claude.json` for Default) says
/// about the questions Claude asks before a chat can continue there. The one place that reads
/// those records and the only place that writes one (folder trust, when a chat moves).
///
/// Claude keeps these per account:
/// - `hasCompletedOnboarding`: the first-run screens (theme, security notes "You're responsible
///   for Claude's actions…") were answered. There is no supported way to skip them, so they are
///   only read: an account that never ran Claude Code shows them when a chat moves there.
/// - `projects[<folder>].hasTrustDialogAccepted`: the person trusted that folder ("Quick safety
///   check… Yes, I trust this folder"). A folder inside a trusted folder counts as trusted.
///
/// These keys are Claude's own, not a documented interface; reading or writing them fails safe
/// (nothing read means "not answered", a file that does not parse is never written).
public struct ClaudeAccountState {
    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    /// The account's state file.
    public func stateFile(for profile: Profile) -> URL {
        if let dir = profile.configDir {
            return URL(fileURLWithPath: dir).appendingPathComponent(".claude.json")
        }
        return env.home.appendingPathComponent(".claude.json")
    }

    /// True once the account has been through Claude's first-run screens.
    public func hasCompletedFirstRun(_ profile: Profile) -> Bool {
        guard let state = load(profile) else { return false }
        return Self.hasCompletedFirstRun(state)
    }

    /// True when the account trusts `folder` (or a folder that holds it).
    public func trusts(folder: String, in profile: Profile) -> Bool {
        guard let state = load(profile) else { return false }
        return Self.trusts(folder: folder, state: state, caseInsensitive: env.caseInsensitivePaths)
    }

    /// Claude's own word for the kind of organization the login belongs to
    /// (`oauthAccount.organizationType`, such as `claude_team`), when the state file has it.
    public func organizationType(_ profile: Profile) -> String? {
        guard let account = load(profile)?["oauthAccount"] as? [String: Any] else { return nil }
        return (account["organizationType"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    public enum TrustCarry: Equatable, Sendable {
        /// The target already trusts the folder.
        case alreadyTrusted
        /// The target now trusts the folder, as the source did.
        case carried
        /// The source never trusted it: nothing is written, Claude asks on the target.
        case notTrustedBySource
        /// The target has no state file Spillover can safely change (never used, a link, not
        /// JSON, or the built-in Default login, which is left to Claude).
        case targetNotWritable
    }

    /// When a conversation in `folder` moves from `source` to `target`: the trust the person gave
    /// that folder on `source` is recorded on `target` too, so Claude does not stop the moved chat
    /// to ask again. Never trusts a folder the person did not trust, and only for the exact folder
    /// (not the parent the source may have trusted). Only accounts Spillover made are written;
    /// the Default login's state file is left to Claude.
    @discardableResult
    public func carryTrust(folder: String, from source: Profile, to target: Profile) throws -> TrustCarry {
        guard let key = Self.projectKey(folder) else { return .notTrustedBySource }
        guard let sourceState = load(source),
            Self.trusts(folder: key, state: sourceState, caseInsensitive: env.caseInsensitivePaths)
        else { return .notTrustedBySource }
        guard target.configDir != nil else { return .targetNotWritable }
        let file = stateFile(for: target)
        guard let data = Self.regularFileData(file), let targetState = Self.object(data) else { return .targetNotWritable }
        if Self.trusts(folder: key, state: targetState, caseInsensitive: env.caseInsensitivePaths) { return .alreadyTrusted }
        guard let updated = Self.withTrust(folder: key, in: targetState) else { return .targetNotWritable }
        try SafeFS.writeAtomic(updated, to: file, mode: nil)
        return .carried
    }

    // MARK: Pure rules (tested)

    static func hasCompletedFirstRun(_ state: [String: Any]) -> Bool {
        state["hasCompletedOnboarding"] as? Bool == true
    }

    /// True when `projects` marks `folder` or a folder above it as trusted.
    static func trusts(folder: String, state: [String: Any], caseInsensitive: Bool) -> Bool {
        guard let projects = state["projects"] as? [String: Any],
            let wanted = PathNormalizer.normalize(folder, caseInsensitive: caseInsensitive)?.key
        else { return false }
        for (path, value) in projects {
            guard let record = value as? [String: Any], record["hasTrustDialogAccepted"] as? Bool == true,
                let key = PathNormalizer.normalize(path, caseInsensitive: caseInsensitive)?.key
            else { continue }
            if wanted == key || wanted.hasPrefix(key.hasSuffix("/") ? key : key + "/") { return true }
        }
        return false
    }

    /// The state file with `folder` marked trusted, every other key kept as it was; nil when the
    /// folder's record is not an object (left alone).
    static func withTrust(folder: String, in state: [String: Any]) -> Data? {
        var state = state
        var projects = state["projects"] as? [String: Any] ?? [:]
        if state["projects"] != nil, !(state["projects"] is [String: Any]) { return nil }
        var record: [String: Any] = [:]
        if let existing = projects[folder] {
            guard let object = existing as? [String: Any] else { return nil }
            record = object
        }
        record["hasTrustDialogAccepted"] = true
        projects[folder] = record
        state["projects"] = projects
        return try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted])
    }

    /// Claude records a folder by its absolute path without a trailing slash.
    static func projectKey(_ folder: String) -> String? {
        guard folder.hasPrefix("/") else { return nil }
        var path = (folder as NSString).standardizingPath
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    // MARK: Reading

    private func load(_ profile: Profile) -> [String: Any]? {
        Self.regularFileData(stateFile(for: profile)).flatMap(Self.object)
    }

    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// The file's bytes when it is a regular file of the current user (never through a link).
    static func regularFileData(_ url: URL) -> Data? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
            attrs[.type] as? FileAttributeType == .typeRegular, SafeFS.isOwnedByCurrentUser(url)
        else { return nil }
        return try? Data(contentsOf: url)
    }
}
