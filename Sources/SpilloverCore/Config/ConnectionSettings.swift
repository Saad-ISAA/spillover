import Foundation

/// What the person chose for the tools Spillover connects to (Setup, Connections), where it
/// differs from what Spillover finds by itself. Every field is optional: nil means "find it".
public struct ConnectionSettings: Codable, Equatable, Sendable {
    public struct HerdrChoice: Codable, Equatable, Sendable {
        /// The `hc` command to use, as an absolute path.
        public var hc: String?
        /// The herdr-core socket to talk to when a chat's terminal does not name one.
        public var socket: String?

        public init(hc: String? = nil, socket: String? = nil) {
            self.hc = hc
            self.socket = socket
        }
    }

    public struct OrcaChoice: Codable, Equatable, Sendable {
        /// Orca's data folder (the one that holds its profile index).
        public var dataDir: String?
        /// The Orca profile to read and change.
        public var profile: String?
        /// The `orca-ide` command to use, as an absolute path.
        public var cli: String?

        public init(dataDir: String? = nil, profile: String? = nil, cli: String? = nil) {
            self.dataDir = dataDir
            self.profile = profile
            self.cli = cli
        }
    }

    public var herdr: HerdrChoice
    public var orca: OrcaChoice

    public init(herdr: HerdrChoice = HerdrChoice(), orca: OrcaChoice = OrcaChoice()) {
        self.herdr = herdr
        self.orca = orca
    }
}

/// The only reader and writer of `connections.json` (owner-only, like every file Spillover keeps).
public struct ConnectionSettingsStore {
    public enum Failure: Error, Equatable, LocalizedError {
        case notAbsolute(String)
        case badProfile(String)

        public var errorDescription: String? {
            switch self {
            case .notAbsolute(let what): return "\(what) must be an absolute path."
            case .badProfile(let id): return "\(id) is not an Orca profile id."
            }
        }
    }

    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    public var file: URL { env.paths.root.appendingPathComponent("connections.json") }

    /// The saved choices; none when the file is missing, unreadable or not safely owned.
    public func load() -> ConnectionSettings {
        guard FileManager.default.fileExists(atPath: file.path),
            SafeFS.trustProblem(file, name: "connections.json") == nil,
            let data = try? Data(contentsOf: file),
            let settings = try? JSONDecoder().decode(ConnectionSettings.self, from: data)
        else { return ConnectionSettings() }
        return settings
    }

    /// Checks and saves `settings`. Paths must be absolute (a `~/` start is expanded).
    public func save(_ settings: ConnectionSettings) throws {
        let clean = try Self.validated(settings, home: env.home.path)
        try SafeFS.ensureDir(env.paths.root)
        try SafeFS.withLock(root: env.paths.root) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try SafeFS.writeAtomic(try encoder.encode(clean), to: file)
        }
    }

    /// Pure rule (tested): empty values mean "find it"; paths are absolute; a profile id is one
    /// Orca could name a folder with.
    static func validated(_ s: ConnectionSettings, home: String) throws -> ConnectionSettings {
        func path(_ value: String?, _ what: String) throws -> String? {
            guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
            let expanded = raw == "~" ? home : raw.hasPrefix("~/") ? home + raw.dropFirst(1) : raw
            guard expanded.hasPrefix("/"), !expanded.contains("\0") else { throw Failure.notAbsolute(what) }
            return expanded
        }
        var out = ConnectionSettings()
        out.herdr.hc = try path(s.herdr.hc, "Herdr's hc")
        out.herdr.socket = try path(s.herdr.socket, "Herdr's socket")
        out.orca.dataDir = try path(s.orca.dataDir, "Orca's data folder")
        out.orca.cli = try path(s.orca.cli, "Orca's orca-ide")
        if let id = s.orca.profile?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            guard OrcaPaths.isProfileId(id) else { throw Failure.badProfile(id) }
            out.orca.profile = id
        }
        return out
    }
}
