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
/// An entry can also carry a token instead (a server that takes a key in a header rather than a
/// browser sign-in). Its headers stay in Spillover's owner-only files and go to chats directly,
/// without the bridge; Spillover never prints or shows them.
///
/// Spillover never reads the sign-ins: it only checks that one exists. It looks for servers to
/// move in across every account's settings, user-wide and per folder.
///
/// Versions of Spillover can run side by side (an app and a CLI), so `servers.json` is the only
/// source: the chats' files are always made from it, and nothing found only in them is kept. A
/// server that is not in it was removed. What a newer version puts in it stays: keys this version
/// does not know are saved back, and `entries` go to chats as they are.
public struct McpLogins {
    /// The bridge version Spillover installs. Raise it on purpose, after reading what changed.
    public static let bridgeVersion = "0.17.4"
    static let firstPort = 34110

    public struct Server: Codable, Equatable, Sendable {
        public let name: String
        public let url: String
        /// The local port the sign-in page returns to (fixed, so it can be forwarded).
        public let port: Int
        /// Set for a token entry: sent with every request, so no sign-in is needed. Secret.
        var headers: [String: String]? = nil
        /// False: only folders that turn it on get it. Nil means every folder.
        var everywhere: Bool? = nil
        /// What a newer version keeps here.
        var others: [String: JSONValue] = [:]

        public var usesToken: Bool { headers != nil }
        public var inEveryFolder: Bool { everywhere ?? true }
    }

    /// Which servers one folder (and everything inside it) turns on or off, against their default.
    public struct FolderRule: Codable, Equatable, Sendable {
        public var on: [String] = []
        public var off: [String] = []
        /// What a newer version keeps here.
        var others: [String: JSONValue] = [:]

        /// The rule with its server names changed (nil takes a name out).
        func renaming(_ change: (String) -> String?) -> FolderRule {
            FolderRule(on: on.compactMap(change), off: off.compactMap(change), others: others)
        }
    }

    /// The servers a folder's chats get, for the apps' Folders page.
    public struct FolderServers: Encodable, Equatable, Sendable {
        public let folder: String
        public let on: [String]
        /// This folder itself has a rule (not only inherited ones).
        public let custom: Bool
        /// Of all of Spillover's servers, those the folder's normal setup has too: turned off here, that
        /// one starts instead. Nil when there are none.
        public var alsoOwn: [String]? = nil
    }

    public struct Status: Encodable, Equatable, Sendable {
        public let name: String
        /// Scheme, host and path only: a query can hold a key.
        public let address: String
        public let port: Int
        /// True for a token entry, and for a sign-in entry once it is signed in.
        public let signedIn: Bool
        /// A token entry: nothing to sign in to.
        public let token: Bool
        /// Given to every folder unless a folder turns it off; false: only folders that turn it on.
        public let everywhere: Bool
    }

    /// A server in an account's settings that could move into Spillover, for every account.
    public struct Candidate: Encodable, Equatable, Sendable {
        /// Stable for the same address (and token): pass it to `share`.
        public let id: String
        public let name: String
        public let address: String
        /// It carries a token (headers) rather than signing in.
        public let token: Bool
        /// Where it is set up now, as "account" or "account: folder".
        public let places: [String]
    }

    /// One place a server is set up: an account, user-wide (`folder` nil) or for one folder.
    struct Place: Equatable {
        let profile: Profile
        let folder: String?
        let entryName: String
    }

    struct Found {
        let id: String
        let name: String
        let url: String
        let headers: [String: String]?
        var places: [Place]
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
        case usesToken(String)
        case badImport
        case notACommand(String)

        public var errorDescription: String? {
            switch self {
            case .badName(let n): return "'\(n)' is not a usable server name (letters, digits, - and _ only)."
            case .badAddress(let a): return "'\(a)' is not an https address."
            case .exists(let n): return "'\(n)' is already in Spillover's MCP logins."
            case .inNormalSetup(let n):
                return "'\(n)' is already in your normal setup. Use: spillover mcp share \(n)"
            case .unknown(let n): return "No MCP login named '\(n)'."
            case .notEligible(let n):
                return "'\(n)' is not an http server Spillover can share (or several servers have that name: use its id)."
            case .nodeMissing: return "Node.js was not found. Install it, then try again."
            case .installFailed(let why): return "Could not install mcp-remote: \(why)"
            case .claudeMissing: return "Claude Code was not found."
            case .removeFailed(let why): return "Could not take the server out of your normal setup: \(why)"
            case .sameName: return "That is already its name."
            case .usesToken(let n): return "'\(n)' uses a token, so there is nothing to sign in to."
            case .notACommand(let c): return "'\(c)' is not the full path of the spillover command."
            case .badImport: return "That is not a list of MCP servers exported by Spillover."
            }
        }
    }

    struct Store: Codable, Equatable {
        var node: String?
        var servers: [Server] = []
        var folders: [String: FolderRule]?
        /// Entries every folder's chats get as they are, by name: Spillover's own read-only MCP
        /// server (`spillover mcp-server`) when installed, and any a newer version adds.
        var entries: [String: JSONValue]?
        /// What a newer version keeps here.
        var others: [String: JSONValue] = [:]
    }

    /// The name chats know Spillover's own server by.
    public static let ownName = "spillover"

    private static func ownEntry(_ command: String) -> JSONValue {
        .object(["type": .string("stdio"), "command": .string(command), "args": .array([.string("mcp-server")])])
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
    /// Configurations for folders that get a different set of servers than the default.
    var folderConfigs: URL { folder.appendingPathComponent("folders", isDirectory: true) }
    var bridgeFolder: URL { folder.appendingPathComponent("mcp-remote", isDirectory: true) }
    var bridgeScript: URL { bridgeFolder.appendingPathComponent("node_modules/mcp-remote/dist/proxy.js") }
    var loginScript: URL { bridgeFolder.appendingPathComponent("node_modules/mcp-remote/dist/client.js") }

    // MARK: Reading

    public func servers() -> [Server] { load().servers }

    public func status() -> [Status] {
        servers().map {
            Status(
                name: $0.name, address: Self.display($0.url), port: $0.port, signedIn: isSignedIn($0), token: $0.usesToken,
                everywhere: $0.inEveryFolder)
        }
    }

    /// True when the bridge holds a sign-in for `server` (the file is checked, never read).
    public func isSignedIn(_ server: Server) -> Bool {
        if server.usesToken { return true }
        let file = signInFolder(server.name).appendingPathComponent("mcp-remote-v1/\(Self.hash(server.url))_tokens.json")
        return FileManager.default.fileExists(atPath: file.path)
    }

    /// The configuration file the launcher adds to chats, or nil when no server is signed in.
    /// With a folder, only the servers that folder gets (its rules, then each server's default).
    public func chatConfig(for folder: String? = nil) -> URL? {
        let store = load()
        let ready = store.servers.filter { isReady($0, store) }
        let chosen = folder.map { f in ready.filter { gets($0, folder: f, rules: store.folders ?? [:]) } }
            ?? ready.filter(\.inEveryFolder)
        guard !chosen.isEmpty || store.entries?.isEmpty == false else { return nil }
        // The common case, every folder's servers, is the shared file sync writes. It is brought
        // up to date here too: an older version may have written it without the entries.
        if chosen.map(\.name) == ready.filter(\.inEveryFolder).map(\.name) {
            try? sync()
            return FileManager.default.fileExists(atPath: configFile.path) ? configFile : nil
        }
        let names = Set(chosen.map(\.name))
        let key = Self.candidateId(url: chosen.map(\.name).joined(separator: ","), headers: nil)
        let file = folderConfigs.appendingPathComponent("\(key).json")
        do { try update(file) { try config($0) { names.contains($0.name) } } } catch { return nil }
        return file
    }

    private func isReady(_ server: Server, _ store: Store) -> Bool {
        server.usesToken || (store.node != nil && isSignedIn(server))
    }

    /// A chats' file for the list's signed-in servers that `include` picks, and every entry.
    private func config(_ store: Store, _ include: (Server) -> Bool) throws -> Data {
        try Self.config(
            for: store.servers.filter { isReady($0, store) && include($0) },
            node: store.node ?? "", bridge: bridgeScript.path, auth: authFolder.path, entries: store.entries ?? [:])
    }

    /// Writes what `content` makes of the list to `file`, when it changed (nil: leave it). The
    /// list is read again under the lock, so a server removed meanwhile is not written out.
    private func update(_ file: URL, _ content: (Store) throws -> Data?) throws {
        func change() throws -> Data? {
            guard let data = try content(load()), (try? Data(contentsOf: file)) != data else { return nil }
            return data
        }
        guard try change() != nil else { return }
        try SafeFS.withLock(root: env.paths.root) {
            guard let data = try change() else { return }
            try SafeFS.ensureDir(file.deletingLastPathComponent())
            try SafeFS.writeAtomic(data, to: file)
        }
    }

    /// The names of the servers a folder's chats get (signed in or not).
    public func serverNames(for folder: String) -> [String] {
        let store = load()
        return store.servers.filter { gets($0, folder: folder, rules: store.folders ?? [:]) }.map(\.name)
    }

    /// For each folder: the servers its chats get, and whether it has its own rule.
    public func folderServers(_ folders: [String]) -> [FolderServers] {
        let store = load()
        let rules = store.folders ?? [:], own = ToolServers(env: env), names = store.servers.map(\.name)
        return folders.map { f in
            let also = own.alsoOwn(names, for: f)
            return FolderServers(
                folder: f, on: store.servers.filter { gets($0, folder: f, rules: rules) }.map(\.name),
                custom: rules[stored(f, in: rules)] != nil, alsoOwn: also.isEmpty ? nil : also)
        }
    }

    /// Sets which servers `folder` turns on and off (against each server's default); both empty
    /// removes the folder's rule, so it follows its parent folders and the defaults again.
    public func setFolder(_ folder: String, on: [String], off: [String]) throws {
        try SafeFS.withLock(root: env.paths.root) {
            var store = load()
            let names = Set(store.servers.map(\.name))
            for n in on + off where !names.contains(n) { throw McpError.unknown(n) }
            var rules = store.folders ?? [:]
            let k = stored(folder, in: rules)
            if on.isEmpty && off.isEmpty {
                rules[k] = nil
            } else {
                rules[k] = FolderRule(
                    on: Array(Set(on)).sorted(), off: Array(Set(off).subtracting(on)).sorted(), others: rules[k]?.others ?? [:])
            }
            store.folders = rules.isEmpty ? nil : rules
            try save(store)
        }
    }

    /// Gives the folder exactly `names`: works out which to turn on or off against the defaults
    /// and the parent folders' rules.
    public func chooseFolder(_ folder: String, servers names: [String]) throws {
        let store = load()
        var rules = store.folders ?? [:]
        rules[stored(folder, in: rules)] = nil
        var on: [String] = [], off: [String] = []
        for s in store.servers {
            let inherited = gets(s, folder: folder, rules: rules)
            let wanted = names.contains(s.name)
            if wanted && !inherited { on.append(s.name) }
            if !wanted && inherited { off.append(s.name) }
        }
        try setFolder(folder, on: on, off: off)
    }

    /// Whether a server goes to every folder by default, or only to folders that turn it on.
    public func setEverywhere(_ name: String, _ everywhere: Bool) throws {
        try SafeFS.withLock(root: env.paths.root) {
            var store = load()
            guard let i = store.servers.firstIndex(where: { $0.name == name }) else { throw McpError.unknown(name) }
            store.servers[i].everywhere = everywhere ? nil : false
            try save(store)
        }
        try sync()
    }

    /// Servers in any account's settings that can move into Spillover: http servers that sign in,
    /// and http servers with a token. The same server set up in several places is listed once.
    public func candidates() -> [Candidate] {
        found().map { f in
            Candidate(
                id: f.id, name: f.name, address: Self.display(f.url), token: f.headers != nil,
                places: f.places.map(describe))
        }
    }

    // MARK: Changing

    /// Adds a server by address; with `token`, as a token entry (sent as a bearer token).
    @discardableResult
    public func add(name: String, url: String, token: String? = nil) throws -> Server {
        guard Self.isName(name) else { throw McpError.badName(name) }
        guard Self.isAddress(url) else { throw McpError.badAddress(url) }
        if normalSetupServers()[name] != nil { throw McpError.inNormalSetup(name) }
        return try insert(name: name, url: url, headers: token.map { ["Authorization": Self.bearer($0)] })
    }

    /// Moves a server (by candidate id, or by name when only one has it) into Spillover under
    /// `newName` (default: its current name): it is added here first, then removed from every
    /// place it was set up with Claude's own `claude mcp remove`, run as that account. With
    /// `initialFolders`, it is added for those folders only (not every folder), in the same step,
    /// so a remove that fails can never leave it reaching every folder.
    @discardableResult
    public func share(_ ref: String, as newName: String? = nil, initialFolders: [String]? = nil) throws -> Server {
        let all = found()
        let byId = all.filter { $0.id == ref }
        let matches = byId.isEmpty ? all.filter { $0.name == ref } : byId
        guard matches.count == 1, let f = matches.first else {
            if matches.isEmpty, normalSetupServers()[ref] == nil { throw McpError.unknown(ref) }
            throw McpError.notEligible(ref)
        }
        let name = newName ?? f.name
        guard Self.isName(name) else { throw McpError.badName(name) }
        let server = try insert(name: name, url: f.url, headers: f.headers, initialFolders: initialFolders)
        guard let claude = ClaudeCLI(env: env, runner: runner).claudePath() else { throw McpError.claudeMissing }
        var problems: [String] = []
        for place in f.places {
            let childEnv = ProfileEnvironment.apply(place.profile, to: env.processEnv)
            var directory: URL? = nil
            if let folder = place.folder {
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue else {
                    problems.append("\(describe(place)): the folder is gone, so it was left there")
                    continue
                }
                directory = URL(fileURLWithPath: folder, isDirectory: true)
            }
            let result = runner.run(
                claude, ["mcp", "remove", "-s", place.folder == nil ? "user" : "local", "--", place.entryName],
                env: childEnv, timeout: 30, stdin: nil, directory: directory)
            if !result.succeeded {
                problems.append("\(describe(place)): " + Redaction.scrub(String((result.stderr + result.stdout).prefix(200))))
            }
        }
        if !problems.isEmpty { throw McpError.removeFailed(problems.joined(separator: "; ")) }
        return server
    }

    /// Token entries as JSON, to move to another machine of yours (`importServers` there). The
    /// result holds the tokens: send it straight on, never show it.
    public func exportServers(_ names: [String]) throws -> Data {
        let tokens = servers().filter { $0.usesToken && (names.isEmpty || names.contains($0.name)) }
        for n in names where !tokens.contains(where: { $0.name == n }) { throw McpError.unknown(n) }
        let list = tokens.map { ["name": $0.name, "url": $0.url, "headers": $0.headers ?? [:]] as [String: Any] }
        return try JSONSerialization.data(withJSONObject: ["servers": list], options: [.sortedKeys])
    }

    /// Adds the token entries in `data` (from `exportServers`). An entry already here with the
    /// same address and token is skipped. Returns the names added.
    @discardableResult
    public func importServers(_ data: Data) throws -> [String] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let list = obj["servers"] as? [[String: Any]]
        else { throw McpError.badImport }
        var added: [String] = []
        for item in list {
            guard let name = item["name"] as? String, let url = item["url"] as? String,
                let headers = item["headers"] as? [String: String], !headers.isEmpty
            else { throw McpError.badImport }
            if servers().contains(where: { $0.url == url && $0.headers == headers }) { continue }
            guard Self.isName(name) else { throw McpError.badName(name) }
            guard Self.isAddress(url) else { throw McpError.badAddress(url) }
            try insert(name: name, url: url, headers: headers)
            added.append(name)
        }
        return added
    }

    /// Takes a server out. With `forget`, its sign-in is deleted too.
    public func remove(_ name: String, forget: Bool = false) throws {
        try SafeFS.withLock(root: env.paths.root) {
            var store = load()
            guard let server = store.servers.first(where: { $0.name == name }) else { throw McpError.unknown(name) }
            store.servers.removeAll { $0.name == name }
            store.folders = store.folders?.mapValues { $0.renaming { $0 == name ? nil : $0 } }
                .filter { !$0.value.on.isEmpty || !$0.value.off.isEmpty }
            if store.folders?.isEmpty == true { store.folders = nil }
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
            guard !store.servers.contains(where: { $0.name == newName }), store.entries?[newName] == nil else { throw McpError.exists(newName) }
            let old = store.servers[i]
            store.servers[i] = Server(name: newName, url: old.url, port: old.port, headers: old.headers, everywhere: old.everywhere, others: old.others)
            store.folders = store.folders?.mapValues { $0.renaming { $0 == name ? newName : $0 } }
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
        if server.usesToken { throw McpError.usesToken(name) }
        forgetSignIn(server)
        try sync()
    }

    /// Signs `name` in, in the current terminal: the bridge opens the sign-in page (or, with
    /// `deviceCode`, shows a code to enter on any device). Returns the exit status.
    public func login(_ name: String, deviceCode: Bool = false) throws -> Int32 {
        guard let server = servers().first(where: { $0.name == name }) else { throw McpError.unknown(name) }
        if server.usesToken { throw McpError.usesToken(name) }
        let node = try installBridge()
        var args = [loginScript.path, server.url, String(server.port)]
        if deviceCode { args.append("--device-code") }
        let code = runner.runInteractive(node, args, env: bridgeEnvironment(node: node, entry: server.name))
        try sync()
        return code
    }

    /// Writes the chats' configuration from the list and the sign-ins (only when it changed), and
    /// brings the folders' files in line with it.
    public func sync() throws {
        moveSharedSignIns(load().servers)
        try update(configFile) { store in
            let used = store.entries?.isEmpty == false || store.servers.contains { $0.inEveryFolder && isReady($0, store) }
            return used || FileManager.default.fileExists(atPath: configFile.path) ? try config(store, \.inEveryFolder) : nil
        }
        // A folder's file is written when a chat starts there. Until then it must not keep a
        // server that was removed, nor its token. It is never deleted: a chat may be about to read it.
        for file in (try? FileManager.default.contentsOfDirectory(at: folderConfigs, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "json" {
            try update(file) { store in
                guard let data = try? Data(contentsOf: file),
                    let written = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["mcpServers"] as? [String: Any]
                else { return nil }
                return try config(store) { written[$0.name] != nil }
            }
        }
    }

    /// Installs the pinned bridge when it is missing; returns Node's path.
    @discardableResult
    public func installBridge() throws -> String {
        let saved = load().node
        let node = saved.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? findNode()
        guard let node else { throw McpError.nodeMissing }
        if saved != node {
            try SafeFS.withLock(root: env.paths.root) {
                var store = load()
                store.node = node
                try save(store)
            }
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

    // MARK: Spillover's own server

    /// The command chats start Spillover's read-only server with, when it is installed.
    public func ownServer() -> String? {
        guard case .object(let entry)? = load().entries?[Self.ownName], case .string(let command)? = entry["command"] else { return nil }
        return command
    }

    /// Gives every account's chats Spillover's read-only server (`<spillover> mcp-server`).
    /// Returns false when it was already installed with this command.
    @discardableResult
    public func installOwnServer(command: String) throws -> Bool {
        guard command.hasPrefix("/") else { throw McpError.notACommand(command) }
        let changed = try SafeFS.withLock(root: env.paths.root) { () throws -> Bool in
            var store = load()
            if store.servers.contains(where: { $0.name == Self.ownName }) { throw McpError.exists(Self.ownName) }
            let entry = Self.ownEntry(command)
            guard store.entries?[Self.ownName] != entry else { return false }
            store.entries = (store.entries ?? [:]).merging([Self.ownName: entry]) { $1 }
            try save(store)
            return true
        }
        try sync()
        return changed
    }

    /// Takes Spillover's server out of chats again. Returns false when it was not installed.
    @discardableResult
    public func removeOwnServer() throws -> Bool {
        let changed = try SafeFS.withLock(root: env.paths.root) { () throws -> Bool in
            var store = load()
            guard store.entries?.removeValue(forKey: Self.ownName) != nil else { return false }
            if store.entries?.isEmpty == true { store.entries = nil }
            try save(store)
            return true
        }
        try sync()
        return changed
    }

    // MARK: Rules (tested)

    static func isName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 64 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    static func isAddress(_ s: String) -> Bool {
        guard let u = URLComponents(string: s), let host = u.host, !host.isEmpty else { return false }
        return u.scheme == "https" || (u.scheme == "http" && ["localhost", "127.0.0.1"].contains(host))
    }

    /// What kind of server an entry is: its `type`, else http when it has an address, else stdio.
    static func kind(_ entry: [String: Any]) -> String {
        entry["type"] as? String ?? (entry["url"] != nil ? "http" : "stdio")
    }

    /// The servers a state file (`.claude.json`) sets for single folders (Claude's local scope),
    /// as (folder, name, entry), sorted by folder then name.
    static func folderEntries(_ state: [String: Any]) -> [(folder: String, name: String, entry: [String: Any])] {
        let projects = (state["projects"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }
        var out: [(folder: String, name: String, entry: [String: Any])] = []
        for (folder, project) in projects.sorted(by: { $0.key < $1.key }) {
            let servers = (project["mcpServers"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }
            for (name, entry) in servers.sorted(by: { $0.key < $1.key }) { out.append((folder, name, entry)) }
        }
        return out
    }

    /// An http/sse entry with an address and no headers (headers often hold keys, and a server
    /// that needs them does not sign in through a browser).
    static func eligibleURL(_ entry: [String: Any]) -> String? {
        guard ["http", "sse"].contains(kind(entry)), entry["headers"] == nil,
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

    static func config(for servers: [Server], node: String, bridge: String, auth: String, entries kept: [String: JSONValue] = [:]) throws -> Data {
        var entries = kept.mapValues(\.any)
        for s in servers {
            if let headers = s.headers {
                entries[s.name] = ["type": "http", "url": s.url, "headers": headers]
                continue
            }
            entries[s.name] = [
                "type": "stdio", "command": node, "args": [bridge, s.url, String(s.port)],
                "env": ["MCP_REMOTE_CONFIG_DIR": auth + "/" + s.name],
            ]
        }
        return try JSONSerialization.data(withJSONObject: ["mcpServers": entries], options: [.prettyPrinted, .sortedKeys])
    }

    /// A folder as `PathNormalizer` writes it, the same whether or not it exists yet: `display` is
    /// what rules are stored under, `key` what they are compared by. A path that is not absolute is
    /// taken from the current folder.
    static func place(_ folder: String, env: SBEnvironment) -> NormalizedPath {
        let absolute = folder.hasPrefix("/") || folder.hasPrefix("~") ? folder : FileManager.default.currentDirectoryPath + "/" + folder
        return PathNormalizer.normalize(absolute, caseInsensitive: env.caseInsensitivePaths, home: env.home.path)
            ?? NormalizedPath(display: folder, key: folder)
    }

    /// The rules under their folders' normal form. Older versions stored a folder as it was given,
    /// through a link say, so two rules can turn out to be one folder's. They become one: a server
    /// either of them turns off is off, since giving a folder a server it was denied is the worse
    /// mistake. For the rest the rule that already has the normal form has the say, then the first
    /// by name. A folder that is not an absolute path stays as it is.
    static func normalized(_ rules: [String: FolderRule], env: SBEnvironment) -> [String: FolderRule] {
        var out: [String: FolderRule] = [:]
        var stored: [String: String] = [:]
        let places = rules.map { folder, rule in
            (folder, rule, PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path))
        }
        for (folder, rule, place) in places.sorted(by: { ($0.0 == $0.2?.display ? 0 : 1, $0.0) < ($1.0 == $1.2?.display ? 0 : 1, $1.0) }) {
            guard let place else {
                out[folder] = rule
                continue
            }
            guard let first = stored[place.key], let kept = out[first] else {
                stored[place.key] = place.display
                out[place.display] = rule
                continue
            }
            let off = Set(kept.off).union(rule.off)
            out[first] = FolderRule(
                on: Set(kept.on).union(rule.on).subtracting(off).sorted(), off: off.sorted(), others: kept.others.merging(rule.others) { mine, _ in mine })
        }
        return out
    }

    /// The stored folder that is `folder`, whatever its spelling.
    private func stored(_ folder: String, in rules: [String: FolderRule]) -> String {
        let place = Self.place(folder, env: env)
        return rules[place.display] != nil ? place.display : rules.keys.first { compared($0) == place.key } ?? place.display
    }

    /// The compared form of a folder that `normalized` has been over.
    private func compared(_ folder: String) -> String { env.caseInsensitivePaths ? folder.lowercased() : folder }

    /// Whether chats in `folder` get `server`: the most specific folder (itself or a parent) whose
    /// rule names the server decides; otherwise the server's own default.
    private func gets(_ server: Server, folder: String, rules stored: [String: FolderRule]) -> Bool {
        let rules = Dictionary(stored.map { (compared($0.key), $0.value) }) { first, _ in first }
        var path = Self.place(folder, env: env).key
        while true {
            if let r = rules[path] {
                if r.on.contains(server.name) { return true }
                if r.off.contains(server.name) { return false }
            }
            if path == "/" || path.isEmpty { break }
            let parent = (path as NSString).deletingLastPathComponent
            path = parent.isEmpty ? "/" : parent
        }
        return server.inEveryFolder
    }

    /// A token as an Authorization value.
    static func bearer(_ token: String) -> String {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.lowercased().hasPrefix("bearer ") ? t : "Bearer " + t
    }

    /// An http/sse entry with an address and headers: a token entry.
    static func tokenEntry(_ entry: [String: Any]) -> (url: String, headers: [String: String])? {
        guard ["http", "sse"].contains(kind(entry)), let headers = entry["headers"] as? [String: String], !headers.isEmpty,
            let url = entry["url"] as? String, isAddress(url)
        else { return nil }
        return (url, headers)
    }

    /// Stable id for a server: its address and, for a token entry, its headers.
    static func candidateId(url: String, headers: [String: String]?) -> String {
        var key = url
        for (k, v) in (headers ?? [:]).sorted(by: { $0.key < $1.key }) { key += "\n\(k): \(v)" }
        return SHA256.hash(data: Data(key.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    static func nextPort(after servers: [Server]) -> Int {
        let used = Set(servers.map(\.port))
        var port = firstPort
        while used.contains(port) { port += 1 }
        return port
    }

    // MARK: Private

    @discardableResult
    private func insert(name: String, url: String, headers: [String: String]? = nil, initialFolders: [String]? = nil) throws -> Server {
        if headers == nil { try installBridge() }
        let server = try SafeFS.withLock(root: env.paths.root) { () -> Server in
            var store = load()
            guard !store.servers.contains(where: { $0.name == name }), store.entries?[name] == nil else { throw McpError.exists(name) }
            let s = Server(
                name: name, url: url, port: Self.nextPort(after: store.servers), headers: headers,
                everywhere: initialFolders == nil ? nil : false)
            store.servers.append(s)
            if let initialFolders {
                var rules = store.folders ?? [:]
                for f in initialFolders {
                    let k = stored(f, in: rules)
                    var r = rules[k] ?? FolderRule()
                    r.on = Array(Set(r.on + [name])).sorted()
                    r.off.removeAll { $0 == name }
                    rules[k] = r
                }
                store.folders = rules.isEmpty ? nil : rules
            }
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

    /// Every shareable server in every account's settings, user-wide and per folder, merged by
    /// address (and token), without those already in Spillover.
    func found() -> [Found] {
        let mine = servers()
        let profiles = (try? ProfileStore(env: env).all()) ?? [Profile.builtInDefault()]
        let fetcher = AccountUsageFetcher(env: env)
        var byId: [String: Found] = [:]
        var order: [String] = []
        func consider(_ name: String, _ entry: [String: Any], _ place: Place) {
            let url: String, headers: [String: String]?
            if let t = Self.tokenEntry(entry) {
                (url, headers) = (t.url, t.headers)
                if mine.contains(where: { $0.url == url && $0.headers == headers }) { return }
            } else if let u = Self.eligibleURL(entry) {
                (url, headers) = (u, nil)
                if mine.contains(where: { $0.name == name || ($0.url == u && !$0.usesToken) }) { return }
            } else { return }
            let id = Self.candidateId(url: url, headers: headers)
            if byId[id] == nil {
                byId[id] = Found(id: id, name: name, url: url, headers: headers, places: [])
                order.append(id)
            }
            byId[id]!.places.append(place)
        }
        for profile in profiles {
            guard let data = try? Data(contentsOf: fetcher.stateFile(for: profile)),
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            for (name, entry) in (obj["mcpServers"] as? [String: Any] ?? [:]).compactMapValues({ $0 as? [String: Any] }).sorted(by: { $0.key < $1.key }) {
                consider(name, entry, Place(profile: profile, folder: nil, entryName: name))
            }
            for (folder, name, entry) in Self.folderEntries(obj) {
                consider(name, entry, Place(profile: profile, folder: folder, entryName: name))
            }
        }
        return order.compactMap { byId[$0] }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    func describe(_ place: Place) -> String {
        let account = place.profile.displayName
        guard let folder = place.folder else { return "\(account), every folder (as \(place.entryName))" }
        let home = env.home.path
        let shown = folder.hasPrefix(home + "/") ? "~" + folder.dropFirst(home.count) : folder
        return "\(account), \(shown) (as \(place.entryName))"
    }

    /// The normal setup's user-level MCP servers.
    func normalSetupServers() -> [String: [String: Any]] {
        let file = AccountUsageFetcher(env: env).stateFile(for: Profile.builtInDefault())
        guard let data = try? Data(contentsOf: file),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let servers = obj["mcpServers"] as? [String: Any]
        else { return [:] }
        return servers.compactMapValues { $0 as? [String: Any] }
    }

    private func load() -> Store {
        guard SafeFS.trustProblem(storeFile, name: "mcp/servers.json") == nil, let data = try? Data(contentsOf: storeFile) else { return Store() }
        var store = (try? JSONDecoder().decode(Store.self, from: data)) ?? Store()
        // Only in memory: the file changes with the next save.
        store.folders = store.folders.map { Self.normalized($0, env: env) }
        return store
    }

    private func save(_ store: Store) throws {
        try SafeFS.ensureDir(folder)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try SafeFS.writeAtomic(try encoder.encode(store), to: storeFile)
    }
}

// Saved with what a newer version keeps beside the keys this one knows.

extension McpLogins.Server {
    enum CodingKeys: String, CodingKey, CaseIterable { case name, url, port, headers, everywhere }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try c.decode(String.self, forKey: .name), url: try c.decode(String.self, forKey: .url),
            port: try c.decode(Int.self, forKey: .port), headers: try c.decodeIfPresent([String: String].self, forKey: .headers),
            everywhere: try c.decodeIfPresent(Bool.self, forKey: .everywhere), others: try JSONValue.others(decoder, besides: CodingKeys.self))
    }

    public func encode(to encoder: Encoder) throws {
        try others.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(url, forKey: .url)
        try c.encode(port, forKey: .port)
        try c.encodeIfPresent(headers, forKey: .headers)
        try c.encodeIfPresent(everywhere, forKey: .everywhere)
    }
}

extension McpLogins.FolderRule {
    enum CodingKeys: String, CodingKey, CaseIterable { case on, off }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            on: try c.decode([String].self, forKey: .on), off: try c.decode([String].self, forKey: .off),
            others: try JSONValue.others(decoder, besides: CodingKeys.self))
    }

    public func encode(to encoder: Encoder) throws {
        try others.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(on, forKey: .on)
        try c.encode(off, forKey: .off)
    }
}

extension McpLogins.Store {
    /// `spillover`: how builds before `entries` kept Spillover's own server (its command). Only read.
    enum CodingKeys: String, CodingKey, CaseIterable { case node, servers, folders, entries, spillover }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            node: try c.decodeIfPresent(String.self, forKey: .node), servers: try c.decode([McpLogins.Server].self, forKey: .servers),
            folders: try c.decodeIfPresent([String: McpLogins.FolderRule].self, forKey: .folders),
            entries: try c.decodeIfPresent([String: JSONValue].self, forKey: .entries),
            others: try JSONValue.others(decoder, besides: CodingKeys.self))
        if let command = try c.decodeIfPresent(String.self, forKey: .spillover), entries?[McpLogins.ownName] == nil {
            entries = (entries ?? [:]).merging([McpLogins.ownName: McpLogins.ownEntry(command)]) { $1 }
        }
    }

    func encode(to encoder: Encoder) throws {
        try others.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(node, forKey: .node)
        try c.encode(servers, forKey: .servers)
        try c.encodeIfPresent(folders, forKey: .folders)
        try c.encodeIfPresent(entries, forKey: .entries)
    }
}
