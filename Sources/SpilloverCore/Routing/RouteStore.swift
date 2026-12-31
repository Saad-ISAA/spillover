import Foundation

public enum RouteLoad: Equatable {
    /// No routes file: nothing has been assigned yet.
    case missing
    case loaded([Route])
    /// Unreadable or malformed: callers must fail closed.
    case corrupt(String)
    /// Owned by someone else or writable by others: a tampered routes file could swap accounts.
    case insecure(String)
}

public enum RouteError: Error, LocalizedError, Equatable {
    case notAbsolute(String)
    case folderMissing(String)
    case unknownProfile(String)
    case noSuchRoute(String)
    case unreadable(String)
    case noAccountsChosen
    case accountsNeedAuto

    public var errorDescription: String? {
        switch self {
        case .notAbsolute(let p): return "Folder must be an absolute path: \(p)"
        case .folderMissing(let p): return "Folder does not exist: \(p)"
        case .unknownProfile(let id): return "No profile '\(id)'."
        case .noSuchRoute(let p): return "No route for \(p)."
        case .unreadable(let why): return "routes.json is unreadable: \(why)"
        case .noAccountsChosen: return "Choose at least one account for Auto to use."
        case .accountsNeedAuto: return "Accounts can only be chosen for a folder on Auto."
        }
    }
}

/// Registry of routes (the ONLY reader/writer of routes.json and of auto-accounts.json, the
/// accounts chosen for Auto).
public final class RouteStore {
    private struct File: Codable {
        var version: Int
        var routes: [Route]
    }

    private let env: SBEnvironment
    private var paths: SBPaths { env.paths }
    private let lastRead = LastRead()

    /// The routes as last read, and the files they were read from. Listing folders and chats asks
    /// for the routes hundreds of times in a row; reading them resolves every route's folder.
    private final class LastRead: @unchecked Sendable {
        struct Read {
            let files: [FileStamp?]
            let at: TimeInterval
            let routes: [Route]
            let table: RouteTable
        }
        private let lock = NSLock()
        private var value: Read?

        func current(_ files: [FileStamp?], maxAge: TimeInterval) -> Read? {
            lock.lock()
            defer { lock.unlock() }
            guard let v = value, v.files == files else { return nil }
            let age = ProcessInfo.processInfo.systemUptime - v.at
            return age >= 0 && age < maxAge ? v : nil
        }

        func keep(_ read: Read?) {
            lock.lock()
            value = read
            lock.unlock()
        }
    }

    /// A changed file is read again at once. This only bounds how long a symlink changed inside a
    /// route's folder path can go unnoticed by a store that is kept.
    private static let maxAge: TimeInterval = 1

    public init(env: SBEnvironment) {
        self.env = env
    }

    // MARK: Read

    /// Load with integrity checks. The launcher uses this directly so it can fail closed.
    public func load() -> RouteLoad { read().load }

    /// The same, with the table that matches folders to the routes (nil unless they loaded).
    func read() -> (load: RouteLoad, table: RouteTable?) {
        let url = paths.routesFile
        // The folder is checked first: if others could write it, they could also delete
        // routes.json to turn routed folders into unrouted ones.
        if let problem = SafeFS.trustProblem(paths.root, name: "the Spillover folder") {
            return (.insecure(problem), nil)
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return (.missing, nil) }
        if let problem = SafeFS.trustProblem(url, name: "routes.json") { return (.insecure(problem), nil) }

        // Looked at before reading: a write in between shows as another stamp next time.
        let files = [FileStamp(path: url.path), FileStamp(path: paths.chosenAccountsFile.path)]
        if let kept = lastRead.current(files, maxAge: Self.maxAge) { return (.loaded(kept.routes), kept.table) }
        let at = ProcessInfo.processInfo.systemUptime
        let load = readFiles(url)
        guard case .loaded(let routes) = load else {
            lastRead.keep(nil)
            return (load, nil)
        }
        let table = RouteTable(routes: routes, caseInsensitive: env.caseInsensitivePaths)
        lastRead.keep(.init(files: files, at: at, routes: routes, table: table))
        return (load, table)
    }

    private func readFiles(_ url: URL) -> RouteLoad {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { return .corrupt(error.localizedDescription) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let file = try decoder.decode(File.self, from: data)
            guard file.version == 1 else { return .corrupt("unsupported version \(file.version)") }
            for route in file.routes
            where PathNormalizer.normalize(route.folder, caseInsensitive: env.caseInsensitivePaths) == nil {
                return .corrupt("route with an invalid folder")
            }
            let choices = try loadChoices()
            return .loaded(file.routes.map { route in
                var route = route
                route.accounts = choices[key(route.folder)]?.accounts ?? route.accounts
                return route
            })
        } catch ChoiceProblem.corrupt(let why) {
            return .corrupt(why)
        } catch ChoiceProblem.insecure(let why) {
            return .insecure(why)
        } catch {
            return .corrupt("\(error)")
        }
    }

    /// Routes for display/editing; throws instead of returning the failure cases.
    public func routes() throws -> [Route] {
        switch load() {
        case .missing: return []
        case .loaded(let r): return r.sorted { $0.folder < $1.folder }
        case .corrupt(let why), .insecure(let why): throw RouteError.unreadable(why)
        }
    }

    /// The route set on exactly this folder, if any.
    public func route(on folder: String) throws -> Route? {
        guard let path = PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path) else { return nil }
        return try routes().first { sameFolder($0.folder, path.display) }
    }

    public func routes(referencing profileId: String) throws -> [Route] {
        try routes().filter { $0.profileId == profileId }
    }

    // MARK: Write

    /// Assign `folder` (and everything below it) to a profile. Replaces an existing route for the
    /// same folder. `knownProfileIDs` lets callers validate without this store knowing profiles.
    /// `accounts` limits a folder on Auto to some accounts; by default it keeps its limit.
    @discardableResult
    public func set(
        folder: String, profileId: String, knownProfileIDs: Set<String>, requireExisting: Bool = true,
        accounts: AutoAccountsChange = .keep
    ) throws -> Route {
        guard folder.hasPrefix("/") || folder.hasPrefix("~") else { throw RouteError.notAbsolute(folder) }
        guard
            let normalized = PathNormalizer.normalize(
                folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path)
        else { throw RouteError.notAbsolute(folder) }
        if requireExisting {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: normalized.display, isDirectory: &isDir),
                isDir.boolValue
            else { throw RouteError.folderMissing(normalized.display) }
        }
        guard knownProfileIDs.contains(profileId) else { throw RouteError.unknownProfile(profileId) }
        if case .only(let ids) = accounts {
            guard profileId == Profile.autoID else { throw RouteError.accountsNeedAuto }
            guard !ids.isEmpty else { throw RouteError.noAccountsChosen }
            if let unknown = ids.first(where: { !knownProfileIDs.contains($0) || $0 == Profile.autoID }) {
                throw RouteError.unknownProfile(unknown)
            }
        }

        return try SafeFS.withLock(root: paths.root) {
            var current = try routes()
            var choices = try self.choices()
            let key = self.key(normalized.display)
            let before = current.first { sameFolder($0.folder, normalized.display) }
            Self.keep(current, in: &choices, key: self.key)
            current.removeAll { sameFolder($0.folder, normalized.display) }
            var route = Route(folder: normalized.display, profileId: profileId)
            switch accounts {
            case .keep:
                route.accounts = choices[key]?.accounts
                // Going to Auto below a limited folder does not widen it. (One already on Auto with
                // every account was given that with `all`.)
                if route.accounts == nil, profileId == Profile.autoID, before?.profileId != Profile.autoID {
                    route.accounts = Self.limited(above: normalized, among: current, env: env)?.accounts
                }
            case .all: break
            case .only(let ids): route.accounts = ids.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
            }
            current.append(route)
            // Cut off between the two files, the folder keeps a limit: a choice is written before
            // the route that needs it, and taken away only after the route is.
            if let accounts = route.accounts { choices[key] = Choice(folder: route.folder, accounts: accounts) }
            try save(choices)
            try save(current)
            if route.accounts == nil, choices.removeValue(forKey: key) != nil { try save(choices) }
            return route
        }
    }

    /// Takes the folder's route away. The accounts chosen for it stay, for when it is on Auto again.
    public func remove(folder: String) throws {
        guard
            let normalized = PathNormalizer.normalize(
                folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path)
        else { throw RouteError.notAbsolute(folder) }
        try SafeFS.withLock(root: paths.root) {
            let current = try routes()
            let kept = current.filter { !sameFolder($0.folder, normalized.display) }
            guard kept.count != current.count else { throw RouteError.noSuchRoute(normalized.display) }
            try save(kept, from: current)
        }
    }

    /// Used when a profile is removed: drop every route that points at it.
    public func removeAll(referencing profileId: String) throws {
        try SafeFS.withLock(root: paths.root) {
            let current = try routes()
            let kept = current.filter { $0.profileId != profileId }
            if kept.count != current.count { try save(kept, from: current) }
        }
    }

    // MARK: Chosen accounts

    /// The accounts chosen for Auto on exactly this folder, whatever it is on now (also nothing).
    public func choice(on folder: String) throws -> [String]? {
        guard let path = PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path) else { return nil }
        return try choices()[key(path.display)]?.accounts ?? route(on: folder)?.accounts
    }

    /// The route above `folder` that limits Auto, if the nearest one does.
    public func limitAbove(_ folder: String) throws -> Route? {
        guard let path = PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path) else { return nil }
        return Self.limited(above: path, among: try routes().filter { !sameFolder($0.folder, path.display) }, env: env)
    }

    private static func limited(above path: NormalizedPath, among routes: [Route], env: SBEnvironment) -> Route? {
        let above = RouteTable(routes: routes, caseInsensitive: env.caseInsensitivePaths).nearest(path)?.route
        return above?.autoAccounts == nil ? nil : above
    }

    /// The accounts a folder starts from when it goes to Auto, and where they come from.
    public struct AutoChoice: Encodable, Equatable, Sendable {
        public let accounts: [String]
        /// The folder they were chosen for: this one, or the limited one above it.
        public let folder: String
        /// Where they come from, in a sentence.
        public let note: String
        /// Said when these accounts are changed: the folders below with their own copy of them.
        public let copiesNote: String?
    }

    /// What `set` with `.keep` would give the folder on Auto: its own choice, else the one of the
    /// limited folder above it. Nil means every account.
    public func autoChoice(for folder: String) throws -> AutoChoice? {
        let route = try route(on: folder)
        if let own = try choice(on: folder), let path = PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path) {
            let root = key(path.display), below = root.hasSuffix("/") ? root : root + "/"
            let copies = try everyChoice().filter { key($0.folder).hasPrefix(below) && Set($0.accounts) == Set(own) }.map(\.folder)
            return AutoChoice(
                accounts: own, folder: path.display,
                note: "These are the accounts chosen for this folder\(route?.autoAccounts == nil ? " earlier" : "").",
                copiesNote: copies.isEmpty ? nil : "Folders below it that keep their own copy of the earlier accounts: \(copies.joined(separator: ", ")).")
        }
        guard route?.profileId != Profile.autoID, let above = try limitAbove(folder), let accounts = above.autoAccounts else { return nil }
        return AutoChoice(accounts: accounts, folder: above.folder, note: "These are the accounts chosen for \(above.folder).", copiesNote: nil)
    }

    /// The choices that wait: their folder is on one account, or has none.
    public func waitingChoices() throws -> [(folder: String, accounts: [String])] {
        try everyChoice().filter { !$0.inUse }.map { ($0.folder, $0.accounts) }
    }

    /// Every choice of a folder that still exists.
    private func everyChoice() throws -> [(folder: String, accounts: [String], inUse: Bool)] {
        let routes = try routes()
        var all = try choices()
        Self.keep(routes, in: &all, key: key)
        return all.sorted { $0.key < $1.key }.compactMap { k, choice in
            guard FileManager.default.fileExists(atPath: choice.folder) else { return nil }
            return (choice.folder, choice.accounts, routes.first { key($0.folder) == k }?.profileId == Profile.autoID)
        }
    }

    /// Every account some folder's choice names, also one removed since.
    func chosenIds() throws -> Set<String> {
        Set(try choices().values.flatMap(\.accounts)).union(((try? routes()) ?? []).flatMap { $0.accounts ?? [] })
    }

    /// The choices have a file of their own: a version from before them reads routes.json without
    /// `accounts` and writes it back so, which would make the folder's Auto use every account.
    /// The copy in routes.json counts only for a folder this file does not name (the file was lost).
    private struct ChoiceFile: Codable {
        var version: Int
        var folders: [Choice]
    }

    private struct Choice: Codable, Equatable {
        var folder: String
        var accounts: [String]
    }

    /// The choices file can't be used. Callers refuse, as for routes.json.
    private enum ChoiceProblem: Error { case corrupt(String), insecure(String) }

    /// By normalised folder.
    private func loadChoices() throws -> [String: Choice] {
        let url = paths.chosenAccountsFile, name = SBPaths.chosenAccountsName
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        if let problem = SafeFS.trustProblem(url, name: name) { throw ChoiceProblem.insecure(problem) }
        let file: ChoiceFile
        do { file = try JSONDecoder().decode(ChoiceFile.self, from: Data(contentsOf: url)) } catch { throw ChoiceProblem.corrupt("\(name): \(error)") }
        guard file.version == 1 else { throw ChoiceProblem.corrupt("\(name): unsupported version \(file.version)") }
        return Dictionary(file.folders.map { (key($0.folder), $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func choices() throws -> [String: Choice] {
        do { return try loadChoices() } catch ChoiceProblem.corrupt(let why), ChoiceProblem.insecure(let why) { throw RouteError.unreadable(why) }
    }

    /// Adds the choices the routes carry (from `load`, so the file's own come first).
    private static func keep(_ routes: [Route], in choices: inout [String: Choice], key: (String) -> String) {
        for r in routes { if let accounts = r.accounts, choices[key(r.folder)] == nil { choices[key(r.folder)] = Choice(folder: r.folder, accounts: accounts) } }
    }

    private func save(_ choices: [String: Choice]) throws {
        if choices.isEmpty, !FileManager.default.fileExists(atPath: paths.chosenAccountsFile.path) { return }
        guard try choices != self.choices() else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let folders = choices.sorted { $0.key < $1.key }.map(\.value)
        try SafeFS.ensureDir(paths.root)
        try SafeFS.writeAtomic(try encoder.encode(ChoiceFile(version: 1, folders: folders)), to: paths.chosenAccountsFile)
    }

    /// Saves fewer routes than there were, keeping the choices of those that go.
    private func save(_ routes: [Route], from before: [Route]) throws {
        var choices = try self.choices()
        Self.keep(before, in: &choices, key: key)
        try save(choices)
        try save(routes)
    }

    private func key(_ folder: String) -> String {
        PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths)?.key ?? folder
    }

    // MARK: Internals

    /// Compares normalised keys, so legacy non-canonical entries are recognised too.
    private func sameFolder(_ a: String, _ b: String) -> Bool {
        let ci = env.caseInsensitivePaths
        guard let ka = PathNormalizer.normalize(a, caseInsensitive: ci)?.key,
            let kb = PathNormalizer.normalize(b, caseInsensitive: ci)?.key
        else { return a == b }
        return ka == kb
    }

    private func save(_ routes: [Route]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(File(version: 1, routes: routes))
        try SafeFS.ensureDir(paths.root)
        try SafeFS.writeAtomic(data, to: paths.routesFile)
    }
}
