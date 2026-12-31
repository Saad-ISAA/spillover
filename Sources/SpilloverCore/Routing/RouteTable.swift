import Foundation

/// One folder -> profile assignment. `folder` is always a `PathNormalizer` display path.
public struct Route: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var folder: String
    public var profileId: String
    public var createdAt: Date
    /// A folder on Auto: the only accounts Auto may use there (ids). Nil, and absent from the
    /// file, means every account. An empty list allows none; it is never read as every account.
    /// It stays while the folder is on one account, so going back to Auto does not widen it.
    /// `RouteStore` keeps the choice in a file of its own; the one in routes.json is a second copy.
    public var accounts: [String]?
    public var id: String { folder }

    public init(folder: String, profileId: String, createdAt: Date = Date(), accounts: [String]? = nil) {
        self.folder = folder
        self.profileId = profileId
        self.createdAt = createdAt
        self.accounts = accounts
    }

    /// The accounts Auto is limited to here; nil when it is not limited, or the folder is not on Auto.
    public var autoAccounts: [String]? { profileId == Profile.autoID ? accounts : nil }
}

/// The only implementation of "which route covers this path": longest folder prefix wins.
/// (A route for `/work` covers `/work` and `/work/anything/below`, but not `/work-other`.)
public struct RouteTable: Sendable {
    private struct Entry {
        let key: String
        let route: Route
    }

    /// Tells one built table from another (tests check that a kept one is used).
    private let made = UUID()

    func isSame(as other: RouteTable) -> Bool { made == other.made }

    private let entries: [Entry]
    private let caseInsensitive: Bool

    /// Route folders are normalised again here, so a hand-edited or legacy `routes.json` entry
    /// ("/work/", "/a/../work", decomposed Unicode) still matches instead of silently falling back.
    public init(routes: [Route], caseInsensitive: Bool) {
        self.caseInsensitive = caseInsensitive
        entries = routes.map { r in
            let key =
                PathNormalizer.normalize(r.folder, caseInsensitive: caseInsensitive)?.key
                ?? (caseInsensitive ? r.folder.lowercased() : r.folder)
            return Entry(key: key, route: r)
        }
    }

    /// The route a folder uses, and whether it came through the folder's main repository: a folder
    /// inside a git worktree with no route of its own (on it or its parents up to the worktree's
    /// top) uses its main repository's route, if the main repository has one that does not cover
    /// the worktree too. A route covering both (on `/`, `~` or any shared parent) says nothing
    /// about the repository: the worktree then keeps its usual match (a nearer route above it,
    /// say). Accounts (`Resolver`) and models (`FolderModels`) both resolve this way.
    public func nearest(_ path: NormalizedPath) -> (route: Route, viaMainRepository: Bool)? {
        if let route = mainRepositoryRoute(path) { return (route, true) }
        return match(path).map { ($0, false) }
    }

    private func mainRepositoryRoute(_ path: NormalizedPath) -> Route? {
        guard let found = WorktreeRule.find(from: path.display),
            let root = PathNormalizer.normalize(found.worktreeRoot, caseInsensitive: caseInsensitive),
            // Git's record must name this folder's `.git`. Compare the folders, not the files: a
            // `.git` symlinked to a real worktree's `.git` resolves to the same file, but sits in
            // another folder.
            (found.recordedGitFile as NSString).lastPathComponent.lowercased() == ".git",
            let recordedFolder = PathNormalizer.normalize(
                (found.recordedGitFile as NSString).deletingLastPathComponent, caseInsensitive: caseInsensitive),
            recordedFolder.key == root.key,
            match(path, within: root) == nil,
            let main = PathNormalizer.normalize(found.mainRepository, caseInsensitive: caseInsensitive),
            let route = match(main, notCovering: path)
        else { return nil }
        return route
    }

    public func match(_ path: NormalizedPath) -> Route? {
        var best: Entry?
        for entry in entries where Self.covers(entry.key, path.key) {
            if entry.key.count > (best?.key.count ?? -1) { best = entry }
        }
        return best?.route
    }

    /// The longest route covering `path` that sits at `root` or below it (nil if the nearest
    /// route is above `root`).
    public func match(_ path: NormalizedPath, within root: NormalizedPath) -> Route? {
        var best: Entry?
        for entry in entries where Self.covers(entry.key, path.key) && Self.covers(root.key, entry.key) {
            if entry.key.count > (best?.key.count ?? -1) { best = entry }
        }
        return best?.route
    }

    /// The route matching `main`, unless that route also covers `path` (then `path`'s own match,
    /// which may be nearer, decides).
    public func match(_ main: NormalizedPath, notCovering path: NormalizedPath) -> Route? {
        var best: Entry?
        for entry in entries where Self.covers(entry.key, main.key) {
            if entry.key.count > (best?.key.count ?? -1) { best = entry }
        }
        guard let best, !Self.covers(best.key, path.key) else { return nil }
        return best.route
    }

    private static func covers(_ folder: String, _ path: String) -> Bool {
        folder == "/" || path == folder || path.hasPrefix(folder + "/")
    }
}
