import Foundation

/// Lets an isolated profile reuse configuration from another profile (usually Default) through
/// symlinks, while credentials, history and sessions always stay separate.
public struct ProfileSharing {
    /// Items that may be shared. Anything else is refused.
    public static let shareable: [String] = [
        "settings.json", "CLAUDE.md", "skills", "agents", "commands", "hooks", "plugins",
        "output-styles", "keybindings.json", mcpServers,
    ]

    /// Items a new account links by default when it is added: everything except the ones people
    /// usually keep per account (its settings, output styles and key bindings).
    public static var suggested: [String] {
        shareable.filter { !["settings.json", "output-styles", "keybindings.json"].contains($0) }
    }

    /// MCP servers added with `claude mcp add` live in the account's state file (`.claude.json`),
    /// next to its sign-in details, so they cannot be linked into place like the other items.
    /// Sharing them links this name to the source account's state file, and the launcher gives
    /// Claude that link with `--mcp-config`: Claude reads the servers itself; Spillover never
    /// reads or copies the entries (which often hold API keys).
    public static let mcpServers = "mcp-servers.json"

    /// Items that must never be linked between accounts: account identity, credentials,
    /// conversation history and per-session state. Checked even if `shareable` grows.
    public static let neverShare: Set<String> = [
        ".claude.json", ".credentials.json", "projects", "sessions", "history.jsonl", "todos",
        "shell-snapshots", "session-env", "file-history", "statsig", "ide", "backups",
        "paste-cache", "debug", "security", "policy-limits.json", "remote-settings.json",
    ]

    public enum ItemState: Equatable, Sendable {
        case absent
        case local
        case linked(to: String)
    }

    public enum ShareError: Error, Equatable, LocalizedError {
        case notShareable(String)
        case targetIsDefault
        case sameProfile
        case sourceMissing(String)
        case conflict(String)

        public var errorDescription: String? {
            switch self {
            case .notShareable(let i): return "'\(i)' cannot be shared between accounts."
            case .targetIsDefault: return "The Default profile cannot receive shared items."
            case .sameProfile: return "Source and target are the same profile."
            case .sourceMissing(let i): return "The source profile has no '\(i)'."
            case .conflict(let i):
                return "'\(i)' already exists in the target profile. Use replace to keep a backup and link."
            }
        }
    }

    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    public static func isShareable(_ item: String) -> Bool {
        shareable.contains(item) && !neverShare.contains(item) && !item.contains("/")
            && !item.contains("..")
    }

    func directory(of profile: Profile) -> URL {
        URL(fileURLWithPath: profile.configDir ?? env.paths.defaultClaudeDir.path, isDirectory: true)
    }

    /// How an item is named on screen.
    public static func label(_ item: String) -> String {
        item == mcpServers ? "MCP servers" : item
    }

    /// Where a shared item comes from in `profile`.
    func sourceURL(of item: String, in profile: Profile) -> URL {
        if item == Self.mcpServers { return AccountUsageFetcher(env: env).stateFile(for: profile) }
        return directory(of: profile).appendingPathComponent(item)
    }

    /// True when `profile` has the item to share.
    public func canShare(_ item: String, from profile: Profile) -> Bool {
        FileManager.default.fileExists(atPath: sourceURL(of: item, in: profile).path)
    }

    /// The account's link to shared MCP servers, when it has one that still resolves.
    public func sharedMcpConfig(for profile: Profile) -> URL? {
        guard !profile.isDefault, case .linked = state(of: Self.mcpServers, in: profile) else { return nil }
        let link = directory(of: profile).appendingPathComponent(Self.mcpServers)
        return FileManager.default.fileExists(atPath: link.path) ? link : nil
    }

    /// Keys of settings.json that say which plugins are on and where they come from.
    static let pluginSwitches = ["enabledPlugins", "extraKnownMarketplaces"]

    /// An account that shares the plugins folder also gets the source account's plugin switches
    /// (`enabledPlugins`, `extraKnownMarketplaces`), so the shared plugins are actually on. The
    /// source's entries win; the account's own extra entries and every other setting stay.
    /// Returns true when the account's settings.json changed.
    @discardableResult
    public func syncPluginSwitches(for profile: Profile) -> Bool {
        guard !profile.isDefault, case .linked(let dest) = state(of: "plugins", in: profile) else { return false }
        // A shared settings.json already carries them.
        if case .linked = state(of: "settings.json", in: profile) { return false }
        let pluginsLink = directory(of: profile).appendingPathComponent("plugins")
        let sourceDir = URL(fileURLWithPath: dest, relativeTo: pluginsLink.deletingLastPathComponent())
            .standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath()
        // Only from an account Spillover knows, and only a settings file no one else can change:
        // these switches decide which plugin code runs.
        let known = ((try? ProfileStore(env: env).all()) ?? []) + [Profile.builtInDefault()]
        guard known.contains(where: { directory(of: $0).resolvingSymlinksInPath().path == sourceDir.path && $0.id != profile.id })
        else { return false }
        let source = sourceDir.appendingPathComponent("settings.json")
        guard SafeFS.trustProblem(sourceDir, name: "the account folder") == nil,
            SafeFS.trustProblem(source, name: "settings.json") == nil
        else { return false }
        let target = directory(of: profile).appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: source),
            let from = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return false }
        var settings: [String: Any] = [:]
        if let existing = try? Data(contentsOf: target) {
            // Never rewrite a settings file that is not a JSON object.
            guard let parsed = (try? JSONSerialization.jsonObject(with: existing)) as? [String: Any] else { return false }
            settings = parsed
        }
        var changed = false
        for key in Self.pluginSwitches {
            guard let theirs = from[key] as? [String: Any], !theirs.isEmpty else { continue }
            var mine = settings[key] as? [String: Any] ?? [:]
            for (k, v) in theirs where !Self.sameJSON(mine[k], v) {
                mine[k] = v
                changed = true
            }
            settings[key] = mine
        }
        guard changed,
            let out = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        else { return false }
        return (try? SafeFS.writeAtomic(out, to: target)) != nil
    }

    /// Whether two JSON values are equal, compared by their encoding (the same on every platform).
    static func sameJSON(_ a: Any?, _ b: Any) -> Bool {
        guard let a else { return false }
        let enc = { (x: Any) in try? JSONSerialization.data(withJSONObject: ["v": x], options: [.sortedKeys]) }
        return enc(a) != nil && enc(a) == enc(b)
    }

    public func state(of item: String, in profile: Profile) -> ItemState {
        let url = directory(of: profile).appendingPathComponent(item)
        let fm = FileManager.default
        if let dest = try? fm.destinationOfSymbolicLink(atPath: url.path) { return .linked(to: dest) }
        return fm.fileExists(atPath: url.path) ? .local : .absent
    }

    /// Link `item` in `target` to the same item in `source`. With `replace`, an existing local
    /// item is renamed to `<item>.spillover-backup-<timestamp>` first (never deleted).
    public func share(_ item: String, from source: Profile, to target: Profile, replace: Bool = false)
        throws
    {
        guard Self.isShareable(item) else { throw ShareError.notShareable(item) }
        guard !target.isDefault else { throw ShareError.targetIsDefault }
        guard source.id != target.id else { throw ShareError.sameProfile }
        let fm = FileManager.default
        let src = sourceURL(of: item, in: source)
        guard fm.fileExists(atPath: src.path) else { throw ShareError.sourceMissing(item) }
        let dst = directory(of: target).appendingPathComponent(item)

        switch state(of: item, in: target) {
        case .linked(let existing) where existing == src.path:
            return
        case .linked:
            try fm.removeItem(at: dst)
        case .local:
            guard replace else { throw ShareError.conflict(item) }
            let stamp = Int(Date().timeIntervalSince1970)
            try fm.moveItem(
                at: dst, to: dst.deletingLastPathComponent()
                    .appendingPathComponent("\(item).spillover-backup-\(stamp)"))
        case .absent:
            break
        }
        try fm.createSymbolicLink(atPath: dst.path, withDestinationPath: src.path)
    }

    /// Remove a link (the source is untouched). Local items are left alone.
    public func unshare(_ item: String, in profile: Profile) throws {
        guard case .linked = state(of: item, in: profile) else { return }
        try FileManager.default.removeItem(at: directory(of: profile).appendingPathComponent(item))
    }
}
