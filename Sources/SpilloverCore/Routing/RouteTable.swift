import Foundation

/// One folder -> profile assignment. `folder` is always a `PathNormalizer` display path.
public struct Route: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var folder: String
    public var profileId: String
    public var createdAt: Date
    public var id: String { folder }

    public init(folder: String, profileId: String, createdAt: Date = Date()) {
        self.folder = folder
        self.profileId = profileId
        self.createdAt = createdAt
    }
}

/// The only implementation of "which route covers this path": longest folder prefix wins.
/// (A route for `/work` covers `/work` and `/work/anything/below`, but not `/work-other`.)
public struct RouteTable: Sendable {
    private struct Entry {
        let key: String
        let route: Route
    }

    private let entries: [Entry]

    /// Route folders are normalised again here, so a hand-edited or legacy `routes.json` entry
    /// ("/work/", "/a/../work", decomposed Unicode) still matches instead of silently falling back.
    public init(routes: [Route], caseInsensitive: Bool) {
        entries = routes.map { r in
            let key =
                PathNormalizer.normalize(r.folder, caseInsensitive: caseInsensitive)?.key
                ?? (caseInsensitive ? r.folder.lowercased() : r.folder)
            return Entry(key: key, route: r)
        }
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
