import Foundation

/// The tool servers (MCP) each folder's chats start without (`~/.spillover/folder-servers.json`,
/// the only reader and writer of it). Nothing is left out until a person chooses. The nearest
/// folder with a choice decides, as for accounts (`RouteTable.nearest`); its list replaces the one
/// above it, so an empty list means every server. `LaunchPlanner` applies it when a chat starts.
///
/// Only names are kept. A file that is broken, or that others could have written, means every
/// server: the choice saves memory, it is not a guard, and must never keep a chat from starting.
public struct FolderServers {
    fileprivate struct Row: Codable, Equatable {
        var folder: String
        var leaveOut: [String]
    }

    private struct File: Codable {
        var version = 1
        var folders: [Row] = []
    }

    /// What applies to a folder.
    public struct Choice: Encodable, Equatable, Sendable {
        public let leaveOut: [String]
        /// The folder it is set on.
        public let setOn: String
        /// Set on the folder itself, not on one above it.
        public let own: Bool
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case notAbsolute(String)
        case folderMissing(String)
        case unreadable(String)
        case badName(String)

        public var errorDescription: String? {
            switch self {
            case .notAbsolute(let p): return "Folder must be an absolute path: \(p)"
            case .folderMissing(let p): return "Folder does not exist: \(p)"
            case .unreadable(let why): return "\(FolderServers.fileName) can't be used: \(why). Nothing was changed."
            case .badName(let n): return "'\(n)' can't be used as a tool server's name here."
            }
        }
    }

    static let fileName = "folder-servers.json"

    /// Said wherever the choice is made.
    public static let about = "New, resumed and moved chats in this folder and the folders below it start without them, which saves the memory of their processes. Chats there can't use their tools."
    public static let runningChats = "Chats already open keep their tool servers until they are restarted."

    private let env: SBEnvironment

    public init(env: SBEnvironment) { self.env = env }

    var file: URL { env.paths.root.appendingPathComponent(Self.fileName) }

    // MARK: Reading

    /// Why the file can't be used (no server is left out then); nil when it can.
    public var problem: String? {
        do { _ = try load(); return nil } catch Failure.unreadable(let why) { return why } catch { return error.localizedDescription }
    }

    /// Every choice, read once: for asking about many folders.
    public struct Choices {
        fileprivate let rows: [String: Row]
        fileprivate let table: RouteTable
        fileprivate let env: SBEnvironment

        /// Nothing chosen anywhere, before the file is read.
        public static let none = Choices(rows: [:], table: RouteTable(routes: [], caseInsensitive: false), env: SBEnvironment.live())

        public var folders: [String] { rows.values.map(\.folder).sorted() }

        public func choice(for folder: String) -> Choice? {
            guard !rows.isEmpty, let path = PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path),
                let on = table.nearest(path)?.route.folder, let key = FolderServers.key(on, env), let row = rows[key]
            else { return nil }
            return Choice(leaveOut: row.leaveOut, setOn: row.folder, own: key == path.key)
        }
    }

    public func choices() -> Choices { choices((try? load()) ?? File()) }

    public func choice(for folder: String) -> Choice? { choices().choice(for: folder) }

    private func choices(_ file: File) -> Choices {
        Choices(
            rows: Dictionary(file.folders.compactMap { r in Self.key(r.folder, env).map { ($0, r) } }, uniquingKeysWith: { a, _ in a }),
            table: RouteTable(routes: file.folders.map { Route(folder: $0.folder, profileId: "") }, caseInsensitive: env.caseInsensitivePaths),
            env: env)
    }

    // MARK: Changing

    /// Chats in `folder` and below start without exactly these servers. An empty list is kept only
    /// where it says something: below a folder that leaves some out.
    public func set(folder: String, leaveOut names: [String]) throws {
        let path = try normalized(folder)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path.display, isDirectory: &isDir), isDir.boolValue else {
            throw Failure.folderMissing(path.display)
        }
        for n in names where !Self.isName(n) { throw Failure.badName(n) }
        try change { file in
            file.folders.removeAll { Self.key($0.folder, env) == path.key }
            guard !names.isEmpty || choices(file).choice(for: path.display)?.leaveOut.isEmpty == false else { return }
            file.folders.append(Row(folder: path.display, leaveOut: Set(names).sorted()))
        }
    }

    /// Takes the folder's own choice away: it follows the folders above it again.
    public func reset(folder: String) throws {
        let path = try normalized(folder)
        try change { $0.folders.removeAll { Self.key($0.folder, env) == path.key } }
    }

    /// What Claude accepts as a name, without what separates names on the command line.
    static func isName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 200 && name == name.trimmingCharacters(in: .whitespacesAndNewlines) && !name.contains(",")
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    // MARK: The file

    fileprivate static func key(_ folder: String, _ env: SBEnvironment) -> String? {
        PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths)?.key
    }

    private func normalized(_ folder: String) throws -> NormalizedPath {
        guard folder.hasPrefix("/") || folder.hasPrefix("~"),
            let path = PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path)
        else { throw Failure.notAbsolute(folder) }
        return path
    }

    private func load() throws -> File {
        guard FileManager.default.fileExists(atPath: file.path) else { return File() }
        if let problem = SafeFS.trustProblem(env.paths.root, name: "the Spillover folder") ?? SafeFS.trustProblem(file, name: Self.fileName) {
            throw Failure.unreadable(problem)
        }
        guard let read = try? JSONDecoder().decode(File.self, from: Data(contentsOf: file)),
            read.folders.allSatisfy({ $0.folder.hasPrefix("/") && $0.leaveOut.allSatisfy(Self.isName) })
        else { throw Failure.unreadable("it is not what Spillover writes") }
        guard read.version == 1 else { throw Failure.unreadable("it was written by another version of Spillover") }
        return read
    }

    private func change(_ body: (inout File) throws -> Void) throws {
        try SafeFS.withLock(root: env.paths.root) {
            var now = try load()
            let before = now.folders
            try body(&now)
            guard now.folders != before else { return }
            now.folders.sort { $0.folder < $1.folder }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try SafeFS.writeAtomic(try encoder.encode(now), to: file)
        }
    }
}
