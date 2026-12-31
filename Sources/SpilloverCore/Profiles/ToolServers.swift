import Foundation

/// The names of the tool servers (MCP) a folder's chats would get, for choosing which to leave out.
/// Their settings (command, arguments, environment, headers, address) can hold keys: only names are
/// taken out of the files (`Names`), so nothing else can be shown, logged or stored.
public struct ToolServers {
    public struct Server: Encodable, Equatable, Sendable {
        public let name: String
        /// Where it comes from, in words; nil for one chosen earlier that is not set up here now.
        public let from: String?
        /// Every chat starts a process of its own for it. False: a remote server, which costs no memory.
        public let process: Bool
        /// What leaving it out can break.
        public let warning: String?
    }

    private let env: SBEnvironment
    /// Files read once for several folders.
    private final class Files {
        var states: [String: StateFile?] = [:]
        var projects: [String: [(place: String, key: String, servers: Names)]] = [:]
        var pathsWorkedOut = 0
    }
    private let files = Files()
    /// How many projects' paths were worked out, for the tests.
    var pathsWorkedOut: Int { files.pathsWorkedOut }

    public init(env: SBEnvironment) { self.env = env }

    /// By name, without Spillover's MCP servers: which of those a folder gets is chosen under MCP
    /// (`underMcp`). `chosen` stay in the list when they are not set up any more, so they can be unticked.
    public func list(for folder: String, chosen: [String] = []) -> [Server] {
        var found: [String: Server] = [:]
        func add(_ names: Names?, _ from: String, _ warning: (String) -> String?) {
            for (name, process) in names?.process ?? [:] where found[name] == nil && FolderServers.isName(name) {
                found[name] = Server(name: name, from: from, process: process, warning: warning(name))
            }
        }
        forEachPlace(folder, plugins: true, add)
        let logins = McpLogins(env: env)
        if logins.ownServer() != nil { add(Names([McpLogins.ownName: true]), "Spillover itself", { _ in nil }) }
        for name in chosen where found[name] == nil { found[name] = Server(name: name, from: nil, process: false, warning: nil) }
        for s in logins.servers() { found[s.name] = nil }
        return found.values.sorted { $0.name < $1.name }
    }

    /// Which of `names` are also in the folder's normal setup (user-wide, for the folder, or in a
    /// `.mcp.json`). Claude starts only Spillover's server of that name when the folder gets it, and
    /// the other one when it does not (seen with 2.1.358).
    func alsoOwn(_ names: [String], for folder: String) -> [String] {
        guard !names.isEmpty else { return [] }
        var own = Set<String>()
        forEachPlace(folder, plugins: false) { names, _, _ in own.formUnion(names?.process.keys.map { $0 } ?? []) }
        return names.filter(own.contains)
    }

    /// What the list says about Spillover's MCP servers; nil when there are none.
    public func underMcp(for folder: String) -> String? {
        let names = McpLogins(env: env).servers().map(\.name)
        guard !names.isEmpty else { return nil }
        let own = alsoOwn(names, for: folder)
        return "Spillover's MCP servers (\(names.joined(separator: ", "))) are chosen under MCP, not here."
            + (own.isEmpty ? "" : " " + Self.ownToo(own))
    }

    /// Said under MCP too, where turning one off would otherwise look like the end of it.
    public static func ownToo(_ names: [String]) -> String {
        names.count == 1
            ? "\(names[0]) is also in your own setup. While it is off under MCP, chats start your own."
            : "\(names.joined(separator: ", ")) are also in your own setup. While one is off under MCP, chats start your own."
    }

    /// Every place a folder's chats get servers from, except Spillover's.
    private func forEachPlace(_ folder: String, plugins withPlugins: Bool, _ add: (Names?, String, (String) -> String?) -> Void) {
        let path = PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path)
        for profile in accounts(folder) {
            let sharing = ProfileSharing(env: env)
            let own = sharing.directory(of: profile)
            let settings = own.appendingPathComponent("settings.json")
            let hooks = withPlugins ? Self.hooksText(settings) : ""
            let warn = { (name: String) in Self.names(name, in: hooks) ? "A hook in your settings points Claude to this server's tools." : nil }

            let file = AccountUsageFetcher(env: env).stateFile(for: profile)
            add(state(file)?.mcpServers, "your setup", warn)
            if let shared = sharing.sharedMcpConfig(for: profile) {
                add(self.state(shared)?.mcpServers, "your setup", warn)
            }
            for (place, key, servers) in projects(file) {
                guard let path, Self.covers(key, path.key) || Self.covers(path.key, key) else { continue }
                add(servers, "set for \(key == path.key ? "this folder" : URL(fileURLWithPath: place).lastPathComponent)", warn)
            }
            for plugin in withPlugins ? plugins(own, settings: settings, folder: path?.display) : [] {
                add(plugin.servers, "the \(plugin.name) plugin") { plugin.warning($0) }
            }
        }
        var at = path.map { URL(fileURLWithPath: $0.display, isDirectory: true) }
        while let here = at {
            // A folder's name as it is, wherever the sentence starts with a capital.
            add(state(here.appendingPathComponent(".mcp.json"))?.mcpServers, "the .mcp.json of \(here.lastPathComponent)") { _ in nil }
            at = here.path == "/" ? nil : here.deletingLastPathComponent()
        }
    }

    private func state(_ file: URL) -> StateFile? {
        if let known = files.states[file.path] { return known }
        let read: StateFile? = Self.read(file)
        files.states[file.path] = .some(read)
        return read
    }

    /// An account's projects that have servers of their own. Their paths are worked out once: that
    /// asks the disk, and there can be hundreds.
    private func projects(_ file: URL) -> [(place: String, key: String, servers: Names)] {
        if let known = files.projects[file.path] { return known }
        let all = (state(file)?.projects ?? [:]).compactMap { place, project -> (place: String, key: String, servers: Names)? in
            guard let servers = project.mcpServers, !servers.process.isEmpty else { return nil }
            files.pathsWorkedOut += 1
            return PathNormalizer.normalize(place, caseInsensitive: env.caseInsensitivePaths).map { (place, $0.key, servers) }
        }
        files.projects[file.path] = all
        return all
    }

    // MARK: Files, names only

    /// An object's keys, and whether each entry starts a process. No value is kept.
    struct Names: Decodable {
        var process: [String: Bool] = [:]

        init(_ process: [String: Bool]) { self.process = process }

        init(from decoder: Decoder) throws {
            let all = try decoder.container(keyedBy: AnyKey.self)
            for key in all.allKeys {
                guard let entry = try? all.nestedContainer(keyedBy: AnyKey.self, forKey: key) else { continue }
                process[key.stringValue] = entry.contains(AnyKey("command"))
            }
        }
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// `.claude.json`, `.mcp.json` and a plugin's own list.
    private struct StateFile: Decodable {
        struct Project: Decodable {
            let mcpServers: Names?
        }
        let mcpServers: Names?
        let projects: [String: Project]?
    }

    private static func read<T: Decodable>(_ url: URL) -> T? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    /// The accounts a chat in the folder can start on now: with Auto, any it may use.
    private func accounts(_ folder: String) -> [Profile] {
        let all = (try? ProfileStore(env: env).all()) ?? [Profile.builtInDefault()]
        guard case .routed(let p, let route) = Resolver(env: env).resolve(cwd: folder, record: false) else { return all.filter(\.isDefault) }
        guard route.profileId == Profile.autoID else { return [p] }
        return [p] + all.filter { $0.id != p.id && route.autoAccounts?.contains($0.id) != false }
    }

    private static func covers(_ above: String, _ below: String) -> Bool {
        above == below || below.hasPrefix(above.hasSuffix("/") ? above : above + "/")
    }

    // MARK: Plugins

    private struct Plugin {
        let name: String
        let servers: Names
        /// Its hooks' text, when it has hooks.
        let hooks: String?

        func warning(_ server: String) -> String? {
            guard let hooks else { return nil }
            return ToolServers.names(server, in: hooks)
                ? "The \(name) plugin's hooks point Claude to this server's tools, so chats can get stuck without it. Keep it, or turn the whole plugin off."
                : "The \(name) plugin's hooks keep running without this server, and what they do may no longer work."
        }
    }

    private struct Switches: Decodable {
        let enabledPlugins: [String: JSONValue]?
    }

    private struct Installed: Decodable {
        struct Place: Decodable {
            let installPath: String?
            let projectPath: String?
        }
        let plugins: [String: [Place]]?
    }

    private func plugins(_ account: URL, settings: URL, folder: String?) -> [Plugin] {
        let folderPlugins = account.appendingPathComponent("plugins")
        // Shared plugins are switched on as in the account they come from (`syncPluginSwitches`).
        let source = folderPlugins.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("settings.json")
        var files = [settings, source]
        if let folder { files += ["settings.json", "settings.local.json"].map { URL(fileURLWithPath: folder).appendingPathComponent(".claude/\($0)") } }
        var on: [String: Bool] = [:]
        for file in files {
            let switches: Switches? = Self.read(file)
            for (plugin, value) in switches?.enabledPlugins ?? [:] { on[plugin] = value != .bool(false) }
        }
        let installed: Installed? = Self.read(folderPlugins.appendingPathComponent("installed_plugins.json"))
        return on.filter(\.value).keys.sorted().flatMap { id -> [Plugin] in
            let places = installed?.plugins?[id] ?? []
            let place = places.first { p in p.projectPath.map { at in folder.map { Self.covers(at, $0) } ?? false } ?? false }
                ?? places.first { $0.projectPath == nil } ?? places.first
            guard let root = place?.installPath.map({ URL(fileURLWithPath: $0, isDirectory: true) }) else { return [] }
            let name = String(id.split(separator: "@").first ?? "")
            let servers = Self.pluginServers(root)
            guard !servers.isEmpty else { return [] }
            return [Plugin(
                name: name, servers: Names(Dictionary(uniqueKeysWithValues: servers.map { ("plugin:\(name):\($0.key)", $0.value) })),
                hooks: Self.pluginHooks(root))]
        }
    }

    /// Declared in the plugin's `.mcp.json`, or in its manifest: there, or in files that names.
    private static func pluginServers(_ root: URL) -> [String: Bool] {
        struct Manifest: Decodable {
            struct List: Decodable {
                var names = Names([:])
                var files: [String] = []
                init(from decoder: Decoder) throws {
                    if var many = try? decoder.unkeyedContainer() {
                        while !many.isAtEnd {
                            let one = try many.decode(List.self)
                            names.process.merge(one.names.process) { a, _ in a }
                            files += one.files
                        }
                    } else if let file = try? decoder.singleValueContainer().decode(String.self) {
                        files = [file]
                    } else {
                        names = try Names(from: decoder)
                    }
                }
            }
            let mcpServers: List?
        }
        let manifest: Manifest? = read(root.appendingPathComponent(".claude-plugin/plugin.json"))
        var out = manifest?.mcpServers?.names.process ?? [:]
        for file in [".mcp.json"] + (manifest?.mcpServers?.files ?? []) {
            let url = root.appendingPathComponent(file).standardizedFileURL
            guard url.path.hasPrefix(root.standardizedFileURL.path + "/") else { continue }
            // With or without `mcpServers` around it.
            let wrapped: StateFile? = read(url), bare: Names? = wrapped?.mcpServers == nil ? read(url) : nil
            out.merge((wrapped?.mcpServers ?? bare)?.process ?? [:]) { a, _ in a }
        }
        return out
    }

    private static func pluginHooks(_ root: URL) -> String? {
        var text = hooksText(root.appendingPathComponent(".claude-plugin/plugin.json"))
        let files = FileManager.default.enumerator(
            at: root.appendingPathComponent("hooks"), includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles])
        var seen = 0
        while let file = files?.nextObject() as? URL, seen < 300 {
            let about = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard about?.isRegularFile == true, (about?.fileSize ?? .max) <= 1 << 20, let data = try? Data(contentsOf: file) else { continue }
            seen += 1
            text += String(decoding: data, as: UTF8.self) + "\n"
        }
        return text.isEmpty ? nil : text
    }

    /// The `hooks` of a settings file, only for looking for a server's name in them.
    private static func hooksText(_ settings: URL) -> String {
        struct Hooks: Decodable { let hooks: JSONValue? }
        let read: Hooks? = read(settings)
        guard let hooks = read?.hooks, hooks != .object([:]), let data = try? JSONEncoder().encode(hooks) else { return "" }
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    /// Whether hooks name a server's tools: `mcp__<server>__<tool>`, as Claude writes the name.
    static func names(_ server: String, in hooks: String) -> Bool {
        let name = String(server.unicodeScalars.map { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" ? Character($0) : "_" })
        return hooks.range(of: "mcp__\(name)(__|[^A-Za-z0-9_-]|$)", options: .regularExpression) != nil
    }
}
