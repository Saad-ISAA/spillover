import Foundation

/// What the Claude chats in a folder run on.
public enum FolderModel: Equatable, Hashable, Sendable {
    /// Whatever Claude, the editor or Orca picks: Spillover changes nothing.
    case usual
    /// A Claude model, on the folder's account.
    case claude(Delegates.ClaudeModel)
    /// A delegate tier's models, through the gateway: the folder's chats go to other providers.
    case tier(Delegates.Tier)

    static let tierPrefix = "tier:"

    /// `usual`, `haiku`, `sonnet`, `opus` or `tier:quick` (as the file, the CLI and the apps name it).
    public init?(id: String) {
        if id == "usual" {
            self = .usual
        } else if let m = Delegates.ClaudeModel(rawValue: id) {
            self = .claude(m)
        } else if id.hasPrefix(Self.tierPrefix), let t = Delegates.Tier(rawValue: String(id.dropFirst(Self.tierPrefix.count))) {
            self = .tier(t)
        } else {
            return nil
        }
    }

    public var id: String {
        switch self {
        case .usual: return "usual"
        case .claude(let m): return m.rawValue
        case .tier(let t): return Self.tierPrefix + t.rawValue
        }
    }

    public var title: String {
        switch self {
        case .usual: return "Claude as usual"
        case .claude(let m): return m.title
        case .tier(let t): return "\(t.title) tier"
        }
    }
}

/// Which model each folder's chats run on (`~/.spillover/folder-models.json`, the only reader and
/// writer of it). Off everywhere until set. The nearest folder with a setting wins, as for
/// accounts (`RouteTable.nearest`), so "Claude as usual" set on a folder is not the same as
/// nothing set: it keeps a setting above it out. The account is not touched; `LaunchPlanner`
/// applies the model when a chat starts.
///
/// It is not in routes.json because versions up to 0.1.28 rewrite that file without the keys they
/// do not know. Here, what this version does not know is kept. A file that is broken, or that
/// others could have written, means Claude as usual: it must never send a chat to the gateway.
public struct FolderModels {
    public struct Choice: Equatable, Sendable {
        public let model: FolderModel
        /// The folder it is set on.
        public let folder: String
        /// That folder is the main repository of the git worktree asked about.
        public let viaMainRepository: Bool
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case notAbsolute(String)
        case folderMissing(String)
        case unreadable(String)
        case noModels

        public var errorDescription: String? {
            switch self {
            case .notAbsolute(let p): return "Folder must be an absolute path: \(p)"
            case .folderMissing(let p): return "Folder does not exist: \(p)"
            case .unreadable(let why): return "folder-models.json can't be used: \(why). Nothing was changed."
            case .noModels: return "No delegate models yet, so there is no tier to run on. Add a provider first: spillover delegate provider add"
            }
        }
    }

    /// The whole file, so saving keeps what other versions put in it.
    private struct Document {
        var root: [String: JSONValue] = ["version": .int(1)]
        var rows: [[String: JSONValue]] = []
    }

    private let env: SBEnvironment

    public init(env: SBEnvironment) { self.env = env }

    public var file: URL { env.paths.root.appendingPathComponent("folder-models.json") }

    // MARK: Reading

    /// Why the file can't be used (every folder then runs Claude as usual); nil when it can.
    public var problem: String? {
        do { _ = try load(); return nil } catch { return Self.why(error) }
    }

    /// The setting that applies to a folder, or nil when none does.
    public func choice(for folder: String) -> Choice? {
        guard let rows = try? load().rows, !rows.isEmpty,
            let path = PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path)
        else { return nil }
        // Same rule as accounts: a row is a route whose target is a model.
        let table = RouteTable(
            routes: rows.map { Route(folder: $0.text("folder"), profileId: $0.text("runsOn")) }, caseInsensitive: env.caseInsensitivePaths)
        // A value from a newer version is one this version can't honour: Claude as usual.
        return table.nearest(path).map {
            Choice(model: FolderModel(id: $0.route.profileId) ?? .usual, folder: $0.route.folder, viaMainRepository: $0.viaMainRepository)
        }
    }

    /// Every setting, by folder.
    public func all() -> [Choice] {
        ((try? load().rows) ?? [])
            .map { Choice(model: FolderModel(id: $0.text("runsOn")) ?? .usual, folder: $0.text("folder"), viaMainRepository: false) }
            .sorted { $0.folder < $1.folder }
    }

    // MARK: Changing

    /// Sets what chats in `folder` and the folders below it run on.
    @discardableResult
    public func set(folder: String, to model: FolderModel) throws -> Choice {
        let path = try normalized(folder)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path.display, isDirectory: &isDir), isDir.boolValue else {
            throw Failure.folderMissing(path.display)
        }
        if case .tier = model, Delegates(env: env).config().models.isEmpty { throw Failure.noModels }
        try change { rows in
            var row = rows.first { key($0) == path.key } ?? [:]
            row["folder"] = .string(path.display)
            row["runsOn"] = .string(model.id)
            // Chosen by the person now, whoever set it before.
            row["setBy"] = nil
            rows.removeAll { key($0) == path.key }
            rows.append(row)
        }
        return Choice(model: model, folder: path.display, viaMainRepository: false)
    }

    /// Takes the folder's own setting away: it follows the folders above it again. False when it
    /// had none.
    @discardableResult
    public func reset(folder: String) throws -> Bool {
        let path = try normalized(folder)
        return try change { rows in
            let before = rows.count
            rows.removeAll { key($0) == path.key }
            return rows.count != before
        }
    }

    /// A Claude model for a folder that has no setting of its own, on behalf of a Spillover
    /// command (`owner`), which may take it back with `giveBack`. Returns the folder's own setting
    /// when it has one. Never a tier: only a person chooses that.
    func give(folder: String, _ model: Delegates.ClaudeModel, owner: String) throws -> FolderModel? {
        let path = try normalized(folder)
        return try change { rows in
            if let own = rows.first(where: { key($0) == path.key }) { return FolderModel(id: own.text("runsOn")) ?? .usual }
            rows.append(["folder": .string(path.display), "runsOn": .string(model.rawValue), "setBy": .string(owner)])
            return nil
        }
    }

    /// Takes back what `owner` gave and no person changed since, but for `keeping`.
    @discardableResult
    func giveBack(owner: String, keeping: String? = nil) throws -> Bool {
        let kept = try keeping.map { try normalized($0).key }
        return try change { rows in
            let before = rows.count
            rows.removeAll { $0.text("setBy") == owner && key($0) != kept }
            return rows.count != before
        }
    }

    // MARK: Telling

    /// A folder's setting and what a chat started there now would run on.
    public struct Report: Encodable, Equatable, Sendable {
        /// `usual`, `haiku`, `sonnet`, `opus` or `tier:quick`.
        public let setting: String
        /// The folder it is set on; nil when nothing is set on the folder or above it.
        public let setOn: String?
        /// `setOn` is the main repository of this git worktree.
        public let viaMainRepository: Bool
        /// The model a chat started now gets; nil when Claude picks it as usual.
        public let model: String?
        /// It runs through the gateway, on another provider's model.
        public let gateway: Bool
        /// A tier's Claude model, for when the gateway does not answer.
        public let fallback: String?
        /// All of it in one line.
        public let summary: String
        /// The ops bot's folder (`OpsLimit`): the apps offer it no tier.
        public let opsBot: Bool
    }

    public func report(for folder: String, at date: Date = Date()) -> Report {
        let choice = self.choice(for: folder)
        let own = choice.map { c in
            PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path)?.key == key(c.folder)
        } ?? false
        let from = choice.map { own ? "set here" : $0.viaMainRepository ? "set on its repository, \($0.folder)" : "set on \($0.folder)" } ?? "nothing set"
        func report(model: String?, gateway: Bool = false, fallback: String? = nil, _ text: String) -> Report {
            Report(
                setting: (choice?.model ?? .usual).id, setOn: choice?.folder, viaMainRepository: choice?.viaMainRepository ?? false,
                model: model, gateway: gateway, fallback: fallback, summary: text,
                opsBot: OpsLimit.applies(to: folder, env: env))
        }
        switch choice?.model ?? .usual {
        case .usual: return report(model: nil, "\(FolderModel.usual.title) (\(from))")
        case .claude(let m): return report(model: m.rawValue, "\(m.title) (\(from))")
        case .tier(let t):
            let d = Delegates(env: env)
            let claude = d.fallbackModel(t)
            let now = d.tierModel(t, at: date)
            let title = "\(FolderModel.tier(t).title) (\(from))"
            guard let model = now.model else {
                return report(model: claude.rawValue, fallback: claude.rawValue, "\(title): a chat started now runs on \(claude.title), because \(now.why)")
            }
            return report(
                model: model, gateway: true, fallback: claude.rawValue,
                "\(title): a chat started now runs on \(model) through the gateway, or on \(claude.title) when the gateway does not answer")
        }
    }

    /// One thing a folder can be set to, as the apps list it.
    public struct Option: Encodable, Equatable, Sendable {
        public let id: String
        public let title: String
        /// What the person has to accept first: the folder's chats go to other providers.
        public let warning: String?
    }

    /// What a folder can be set to. Tiers only when there are models for them.
    public func choices() -> [Option] {
        let d = Delegates(env: env)
        let tiers = d.config().models.isEmpty ? [] : Delegates.Tier.allCases.map(FolderModel.tier)
        return ([.usual] + Delegates.ClaudeModel.allCases.map(FolderModel.claude) + tiers)
            .map { Option(id: $0.id, title: $0.title, warning: warning(for: $0)) }
    }

    /// The choices a folder's menu offers: the ops bot's chats only use Spillover's tools, so its
    /// folder is offered no tier.
    public static func offered(_ choices: [Option], for report: Report) -> [Option] {
        report.opsBot ? choices.filter { $0.warning == nil } : choices
    }

    /// Said in plain words wherever a tier is chosen.
    public func warning(for model: FolderModel) -> String? {
        guard case .tier(let t) = model else { return nil }
        let d = Delegates(env: env)
        let names = d.providerNames(for: t)
        return "Chats in this folder and the folders below it, with the code and files they read, will be sent to other model providers"
            + (names.isEmpty ? "" : " (\(names.joined(separator: ", ")))")
            + " instead of Claude. \(d.fallbackModel(t).title) on the folder's account is used only while delegating is paused or the gateway does not answer."
    }

    /// Why the ops bot's folder offers no tier, for the menu's tooltip.
    public static let opsBotNote = "This is the ops bot: its chats can use only Spillover's tools, so no tier is offered."

    /// Said wherever the setting is changed.
    public static let runningChats = "Chats already open keep their model until they restart."

    // MARK: The file

    private static func why(_ error: Error) -> String {
        if case Failure.unreadable(let why)? = error as? Failure { return why }
        return error.localizedDescription
    }

    private func normalized(_ folder: String) throws -> NormalizedPath {
        guard folder.hasPrefix("/") || folder.hasPrefix("~"),
            let path = PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path)
        else { throw Failure.notAbsolute(folder) }
        return path
    }

    private func key(_ folder: String) -> String? {
        PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths)?.key
    }

    private func key(_ row: [String: JSONValue]) -> String? { key(row.text("folder")) }

    private func load() throws -> Document {
        if let problem = SafeFS.trustProblem(env.paths.root, name: "the Spillover folder") ?? SafeFS.trustProblem(file, name: "folder-models.json") {
            throw Failure.unreadable(problem)
        }
        guard FileManager.default.fileExists(atPath: file.path) else { return Document() }
        guard let root = try? JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: file)) else {
            throw Failure.unreadable("it is not the JSON Spillover writes")
        }
        guard root["version"] == .int(1) else { throw Failure.unreadable("it was written by another version of Spillover") }
        guard case .array(let list)? = root["folders"] else { throw Failure.unreadable("it has no list of folders") }
        let rows = try list.map { value -> [String: JSONValue] in
            guard case .object(let row) = value, case .string(let folder)? = row["folder"], case .string? = row["runsOn"],
                folder.hasPrefix("/"), key(folder) != nil
            else { throw Failure.unreadable("it has an entry without a folder or a setting") }
            return row
        }
        return Document(root: root, rows: rows)
    }

    /// Changes the rows under the lock, and saves when they differ.
    private func change<T>(_ body: (inout [[String: JSONValue]]) throws -> T) throws -> T {
        try SafeFS.withLock(root: env.paths.root) {
            var document = try load()
            let before = document.rows
            let result = try body(&document.rows)
            guard document.rows != before else { return result }
            document.root["folders"] = .array(document.rows.sorted { $0.text("folder") < $1.text("folder") }.map(JSONValue.object))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try SafeFS.writeAtomic(try encoder.encode(document.root), to: file)
            return result
        }
    }
}

extension Dictionary where Key == String, Value == JSONValue {
    /// The text under a key, or "" when there is none.
    fileprivate func text(_ key: String) -> String {
        if case .string(let v)? = self[key] { return v }
        return ""
    }
}
