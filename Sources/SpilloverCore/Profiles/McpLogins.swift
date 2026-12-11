#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// MCP servers that sign in once for the whole machine instead of once per account. Claude keeps
/// an MCP server's sign-in inside each account, so the same server needs a login in every one.
/// A server listed here runs through `mcp-remote` (a small bridge, installed at a pinned version
/// into `~/.spillover/mcp`), which keeps the sign-in in one folder per entry,
/// `~/.spillover/mcp/auth/<name>`, for every account. Each entry is its own sign-in, so one server
/// can be listed more than once (two Cloudflare accounts, say). The launcher gives every chat, on
/// every account, the entries that are signed in.
///
/// Spillover never reads the sign-ins: it only checks that one exists. From your normal setup it
/// reads only the name, address and kind of a server, and only for servers without headers.
public struct McpLogins {
    /// The bridge version Spillover installs. Raise it on purpose, after reading what changed.
    public static let bridgeVersion = "0.17.4"
    static let firstPort = 34110

    public struct Server: Codable, Equatable, Sendable {
        public let name: String
        public let url: String
        /// The local port the sign-in page returns to (fixed, so it can be forwarded).
        public let port: Int
    }

    public struct Status: Encodable, Equatable, Sendable {
        public let name: String
        /// Scheme, host and path only: a query can hold a key.
        public let address: String
        public let port: Int
        public let signedIn: Bool
    }

    /// A server in your normal setup that could sign in once for the machine instead.
    public struct Candidate: Encodable, Equatable, Sendable {
        public let name: String
        public let address: String
    }

    public enum McpError: Error, Equatable, LocalizedError {
        case badName(String)
        case badAddress(String)
        case exists(String)
        case inNormalSetup(String)
        case unknown(String)
        case notEligible(String)
        case nodeMissing
        case installFailed(String)
        case claudeMissing
        case removeFailed(String)
        case sameName

        public var errorDescription: String? {
            switch self {
            case .badName(let n): return "'\(n)' is not a usable server name (letters, digits, - and _ only)."
            case .badAddress(let a): return "'\(a)' is not an https address."
            case .exists(let n): return "'\(n)' is already in Spillover's MCP logins."
            case .inNormalSetup(let n):
                return "'\(n)' is already in your normal setup. Use: spillover mcp share \(n)"
            case .unknown(let n): return "No MCP login named '\(n)'."
            case .notEligible(let n):
                return "'\(n)' in your normal setup is not an http server without headers, so it can't sign in through Spillover."
            case .nodeMissing: return "Node.js was not found. Install it, then try again."
            case .installFailed(let why): return "Could not install mcp-remote: \(why)"
            case .claudeMissing: return "Claude Code was not found."
            case .removeFailed(let why): return "Could not take the server out of your normal setup: \(why)"
            case .sameName: return "That is already its name."
            }
        }
    }

    struct Store: Codable, Equatable {
        var node: String?
        var servers: [Server] = []
    }

    private let env: SBEnvironment
    private let runner: CommandRunning

    public init(env: SBEnvironment, runner: CommandRunning = SystemCommandRunner()) {
        self.env = env
        self.runner = runner
    }

    var folder: URL { env.paths.root.appendingPathComponent("mcp", isDirectory: true) }
    private var storeFile: URL { folder.appendingPathComponent("servers.json") }
    /// What chats get: the signed-in servers, as an MCP configuration.
    public var configFile: URL { folder.appendingPathComponent("config.json") }
    var authFolder: URL { folder.appendingPathComponent("auth", isDirectory: true) }
    var bridgeFolder: URL { folder.appendingPathComponent("mcp-remote", isDirectory: true) }
    var bridgeScript: URL { bridgeFolder.appendingPathComponent("node_modules/mcp-remote/dist/proxy.js") }
    var loginScript: URL { bridgeFolder.appendingPathComponent("node_modules/mcp-remote/dist/client.js") }

    // MARK: Reading

    public func servers() -> [Server] { load().servers }

    public func status() -> [Status] {
        servers().map { Status(name: $0.name, address: Self.display($0.url), port: $0.port, signedIn: isSignedIn($0)) }
    }

    /// True when the bridge holds a sign-in for `server` (the file is checked, never read).
    public func isSignedIn(_ server: Server) -> Bool {
        let file = signInFolder(server.name).appendingPathComponent("mcp-remote-v1/\(Self.hash(server.url))_tokens.json")
        return FileManager.default.fileExists(atPath: file.path)
    }

    /// The configuration file the launcher adds to chats, or nil when no server is signed in.
    public func chatConfig() -> URL? {
        guard servers().contains(where: isSignedIn), FileManager.default.fileExists(atPath: configFile.path) else { return nil }
        return configFile
    }

    /// Servers in your normal setup that can sign in through Spillover (http, no headers).
    public func candidates() -> [Candidate] {
        let taken = Set(servers().map(\.name))
        return normalSetupServers().compactMap { name, entry in
            guard !taken.contains(name), let url = Self.eligibleURL(entry) else { return nil }
            return Candidate(name: name, address: Self.display(url))
        }.sorted { $0.name < $1.name }
    }

    // MARK: Changing

    /// Adds a server by address.
    @discardableResult
    public func add(name: String, url: String) throws -> Server {
        guard Self.isName(name) else { throw McpError.badName(name) }
        guard Self.isAddress(url) else { throw McpError.badAddress(url) }
        if normalSetupServers()[name] != nil { throw McpError.inNormalSetup(name) }
        return try insert(name: name, url: url)
    }

    /// Moves a server from your normal setup to Spillover's MCP logins: it is added here first,
    /// then removed there with Claude's own `claude mcp remove`.
    @discardableResult
    public func share(_ name: String) throws -> Server {
        guard let entry = normalSetupServers()[name] else { throw McpError.unknown(name) }
        guard let url = Self.eligibleURL(entry) else { throw McpError.notEligible(name) }
        let server = try insert(name: name, url: url)
        guard let claude = ClaudeCLI(env: env, runner: runner).claudePath() else { throw McpError.claudeMissing }
        let childEnv = ProfileEnvironment.apply(Profile.builtInDefault(), to: env.processEnv)
        let result = runner.run(claude, ["mcp", "remove", name, "-s", "user"], env: childEnv, timeout: 30)
        guard result.succeeded else {
            throw McpError.removeFailed(Redaction.scrub(String((result.stderr + result.stdout).prefix(300))))
        }
        return server
    }

    /// Takes a server out. With `forget`, its sign-in is deleted too.
    public func remove(_ name: String, forget: Bool = false) throws {
        try SafeFS.withLock(root: env.paths.root) {
            var store = load()
            guard let server = store.servers.first(where: { $0.name == name }) else { throw McpError.unknown(name) }
            store.servers.removeAll { $0.name == name }
            if forget { forgetSignIn(server) }
            try save(store)
        }
        try sync()
    }

    /// Renames an entry (its tools are named after it, `mcp__<name>__…`); the sign-in moves with it.
    public func rename(_ name: String, to newName: String) throws {
        guard name != newName else { throw McpError.sameName }
        guard Self.isName(newName) else { throw McpError.badName(newName) }
        if normalSetupServers()[newName] != nil { throw McpError.inNormalSetup(newName) }
        try SafeFS.withLock(root: env.paths.root) {
            var store = load()
            guard let i = store.servers.firstIndex(where: { $0.name == name }) else { throw McpError.unknown(name) }
            guard !store.servers.contains(where: { $0.name == newName }) else { throw McpError.exists(newName) }
            let old = store.servers[i]
            store.servers[i] = Server(name: newName, url: old.url, port: old.port)
            let from = signInFolder(name), to = signInFolder(newName)
            if FileManager.default.fileExists(atPath: from.path) {
                try? FileManager.default.removeItem(at: to)
                try FileManager.default.moveItem(at: from, to: to)
            }
            try save(store)
        }
        try sync()
    }

    /// Deletes a server's sign-in, so the next `login` starts afresh.
    public func logout(_ name: String) throws {
        guard let server = servers().first(where: { $0.name == name }) else { throw McpError.unknown(name) }
        forgetSignIn(server)
        try sync()
    }

    /// Signs `name` in, in the current terminal: the bridge opens the sign-in page (or, with
    /// `deviceCode`, shows a code to enter on any device). Returns the exit status.
    public func login(_ name: String, deviceCode: Bool = false) throws -> Int32 {
        guard let server = servers().first(where: { $0.name == name }) else { throw McpError.unknown(name) }
        let node = try installBridge()
        var args = [loginScript.path, server.url, String(server.port)]
        if deviceCode { args.append("--device-code") }
        let code = runner.runInteractive(node, args, env: bridgeEnvironment(node: node, entry: server.name))
        try sync()
        return code
    }

    /// Writes the chats' configuration from the list and the sign-ins (only when it changed).
    public func sync() throws {
        let store = load()
        moveSharedSignIns(store.servers)
        guard let node = store.node else { return }
        let data = try Self.config(for: store.servers.filter(isSignedIn), node: node, bridge: bridgeScript.path, auth: authFolder.path)
        if (try? Data(contentsOf: configFile)) == data { return }
        try SafeFS.ensureDir(folder)
        try SafeFS.writeAtomic(data, to: configFile)
    }

    /// Installs the pinned bridge when it is missing; returns Node's path.
    @discardableResult
    public func installBridge() throws -> String {
        var store = load()
        let node = store.node.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? findNode()
        guard let node else { throw McpError.nodeMissing }
        if store.node != node {
            store.node = node
            try SafeFS.withLock(root: env.paths.root) { try save(store) }
        }
        if FileManager.default.fileExists(atPath: bridgeScript.path), FileManager.default.fileExists(atPath: loginScript.path) {
            return node
        }
        let npm = URL(fileURLWithPath: node).deletingLastPathComponent().appendingPathComponent("npm").path
        guard FileManager.default.isExecutableFile(atPath: npm) else { throw McpError.installFailed("npm is not next to \(node)") }
        try SafeFS.ensureDir(bridgeFolder)
        let result = runner.run(
            npm,
            ["install", "--prefix", bridgeFolder.path, "mcp-remote@\(Self.bridgeVersion)", "--ignore-scripts", "--no-audit", "--no-fund", "--save-exact"],
            env: bridgeEnvironment(node: node), timeout: 300)
        guard result.succeeded, FileManager.default.fileExists(atPath: bridgeScript.path) else {
            throw McpError.installFailed(Redaction.scrub(String(result.stderr.suffix(300))))
        }
        return node
    }

    // MARK: Rules (tested)

    static func isName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 64 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    static func isAddress(_ s: String) -> Bool {
        guard let u = URLComponents(string: s), let host = u.host, !host.isEmpty else { return false }
        return u.scheme == "https" || (u.scheme == "http" && ["localhost", "127.0.0.1"].contains(host))
    }

    /// An http/sse entry with an address and no headers (headers often hold keys, and a server
    /// that needs them does not sign in through a browser).
    static func eligibleURL(_ entry: [String: Any]) -> String? {
        let kind = entry["type"] as? String ?? (entry["url"] != nil ? "http" : "stdio")
        guard ["http", "sse"].contains(kind), entry["headers"] == nil,
            let url = entry["url"] as? String, isAddress(url)
        else { return nil }
        return url
    }

    /// `https://host/path` without query or fragment.
    static func display(_ url: String) -> String {
        guard var u = URLComponents(string: url) else { return "?" }
        u.query = nil
        u.fragment = nil
        u.user = nil
        u.password = nil
        return u.string ?? "?"
    }

    /// How the bridge names a server's files (md5 of its address, with no other options).
    static func hash(_ url: String) -> String {
        Insecure.MD5.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func config(for servers: [Server], node: String, bridge: String, auth: String) throws -> Data {
        var entries: [String: Any] = [:]
        for s in servers {
            entries[s.name] = [
                "type": "stdio", "command": node, "args": [bridge, s.url, String(s.port)],
                "env": ["MCP_REMOTE_CONFIG_DIR": auth + "/" + s.name],
            ]
        }
        return try JSONSerialization.data(withJSONObject: ["mcpServers": entries], options: [.prettyPrinted, .sortedKeys])
    }

    static func nextPort(after servers: [Server]) -> Int {
        let used = Set(servers.map(\.port))
        var port = firstPort
        while used.contains(port) { port += 1 }
        return port
    }

    // MARK: Private

    private func insert(name: String, url: String) throws -> Server {
        try installBridge()
        let server = try SafeFS.withLock(root: env.paths.root) { () -> Server in
            var store = load()
            guard !store.servers.contains(where: { $0.name == name }) else { throw McpError.exists(name) }
            let s = Server(name: name, url: url, port: Self.nextPort(after: store.servers))
            store.servers.append(s)
            try save(store)
            return s
        }
        try sync()
        return server
    }

    private func forgetSignIn(_ server: Server) {
        try? FileManager.default.removeItem(at: signInFolder(server.name))
    }

    private func bridgeEnvironment(node: String, entry: String? = nil) -> [String: String] {
        var e = env.processEnv
        let dir = URL(fileURLWithPath: node).deletingLastPathComponent().path
        e["PATH"] = dir + ":" + (e["PATH"] ?? "/usr/bin:/bin")
        if let entry { e["MCP_REMOTE_CONFIG_DIR"] = signInFolder(entry).path }
        return e
    }

    /// The folder holding one entry's sign-in.
    func signInFolder(_ name: String) -> URL { authFolder.appendingPathComponent(name, isDirectory: true) }

    /// 0.1.19 kept one sign-in per address in `auth/` itself: move each into the folder of the
    /// first entry with that address, so nobody signs in again. Files only move, never read.
    private func moveSharedSignIns(_ servers: [Server]) {
        let fm = FileManager.default
        let shared = authFolder.appendingPathComponent("mcp-remote-v1")
        guard let files = try? fm.contentsOfDirectory(atPath: shared.path), !files.isEmpty else { return }
        for s in servers {
            let prefix = Self.hash(s.url) + "_"
            let mine = files.filter { $0.hasPrefix(prefix) }
            guard !mine.isEmpty else { continue }
            let dest = signInFolder(s.name).appendingPathComponent("mcp-remote-v1")
            try? SafeFS.ensureDir(dest)
            for f in mine where !fm.fileExists(atPath: dest.appendingPathComponent(f).path) {
                try? fm.moveItem(at: shared.appendingPathComponent(f), to: dest.appendingPathComponent(f))
            }
        }
    }

    private func findNode() -> String? {
        let path = (env.processEnv["PATH"] ?? "").split(separator: ":").map(String.init)
        let extra = [".local/bin", ".volta/bin"].map { env.home.appendingPathComponent($0).path }
            + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        for dir in path + extra where !dir.isEmpty && !dir.contains("/.spillover/") {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent("node").path
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// The normal setup's user-level MCP servers (only these entries are looked at).
    private func normalSetupServers() -> [String: [String: Any]] {
        let file = AccountUsageFetcher(env: env).stateFile(for: Profile.builtInDefault())
        guard let data = try? Data(contentsOf: file),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let servers = obj["mcpServers"] as? [String: Any]
        else { return [:] }
        return servers.compactMapValues { $0 as? [String: Any] }
    }

    private func load() -> Store {
        guard SafeFS.trustProblem(storeFile, name: "mcp/servers.json") == nil, let data = try? Data(contentsOf: storeFile) else { return Store() }
        return (try? JSONDecoder().decode(Store.self, from: data)) ?? Store()
    }

    private func save(_ store: Store) throws {
        try SafeFS.ensureDir(folder)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try SafeFS.writeAtomic(try encoder.encode(store), to: storeFile)
    }
}
