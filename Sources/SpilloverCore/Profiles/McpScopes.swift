import Foundation

/// MCP servers that the normal setup (the Default account) sets for one folder only: Claude's
/// local scope, what `claude mcp add` does unless told otherwise. Claude keeps them under
/// `projects["<folder>"].mcpServers` in `~/.claude.json`. Sharing MCP servers with another
/// account hands over only the user-wide servers (the top-level `mcpServers`), so these never
/// reach a routed account, even in their own folder.
///
/// This lists them by name, folder and kind only. Their settings (command, arguments,
/// environment, headers, address) can hold keys: they are never kept, logged or shown. The one
/// place an entry is read whole is `share`, which hands it to `claude mcp add-json` on standard input.
///
/// Sharing one makes it reach other accounts:
/// - an http or sse server that Spillover can sign in once for the machine moves into
///   Spillover's MCP logins (`McpLogins.share`), still only for the folders it was set for;
/// - any other server (a stdio command, say) moves to the user scope, where every folder and
///   every account that shares MCP servers gets it: `claude mcp add-json <name> - -s user` (the entry
///   on standard input),
///   then `claude mcp remove <name> -s local` in its folder.
public struct McpScopes {
    public struct LocalServer: Encodable, Equatable, Sendable {
        public let name: String
        /// The folder it is set for, as Claude stores it (absolute).
        public let folder: String
        /// stdio, http or sse.
        public let kind: String
        /// True when sharing moves it into Spillover's MCP logins (keeping it to its folder);
        /// false when sharing moves it to the user scope (every folder).
        public let signsInOnce: Bool
        /// One line for the apps and `spillover status`.
        public let hint: String
        /// What sharing it will do, to ask before `share`.
        public let confirm: String
    }

    public enum Shared: Equatable, Sendable {
        /// Moved into Spillover's MCP logins under this name.
        case login(McpLogins.Server)
        /// Moved to the user scope.
        case everywhere(String)
    }

    public enum ScopeError: Error, Equatable, LocalizedError {
        case unknown(String)
        case severalFolders(String, [String])
        case notInFolder(String, String)
        case userClash(String)
        case loginClash(String)
        case folderGone(String)
        case claudeMissing
        case addFailed(String, String)
        case removeFailed(name: String, folder: String, why: String)
        case cantMoveIn(String)
        case insideClaude

        public var errorDescription: String? {
            switch self {
            case .unknown(let n): return "Your normal setup has no folder-only MCP server named '\(n)'."
            case .severalFolders(let n, let folders):
                return "'\(n)' is set for several folders (\(folders.joined(separator: ", "))). Pick one with --folder <path>."
            case .notInFolder(let n, let f): return "'\(n)' is not set for \(f) in your normal setup."
            case .userClash(let n):
                return "Your normal setup already has a server named '\(n)' for every folder, so this one was left where it is. Rename one of them first."
            case .loginClash(let n):
                return "Spillover's MCP logins already have a server named '\(n)', so this one was left where it is. Rename one of them first."
            case .folderGone(let f): return "\(f) no longer exists, so the server was left where it is."
            case .claudeMissing: return "Claude Code was not found."
            case .addFailed(let n, let why): return "Could not add '\(n)' for every folder (nothing was changed): \(why)"
            case .removeFailed(let n, let f, let why):
                return "'\(n)' now loads in every folder, but it could not be taken out of \(f)'s own setup, so it is set in both places: \(why). "
                    + "To finish, run `claude mcp remove -s local -- \(n)` in that folder."
            case .cantMoveIn(let n): return "'\(n)' could not move into Spillover's MCP logins (it may be there already)."
            case .insideClaude:
                return "Claude Code does not take a server's settings this way from inside a Claude Code chat. Run this from a terminal (or the Spillover app) instead; nothing was changed."
            }
        }
    }

    private let env: SBEnvironment
    private let runner: CommandRunning

    public init(env: SBEnvironment, runner: CommandRunning = SystemCommandRunner()) {
        self.env = env
        self.runner = runner
    }

    // MARK: Reading

    /// The normal setup's folder-only servers, sorted by name then folder.
    public func local() -> [LocalServer] {
        let all = entries()
        let logins = McpLogins(env: env, runner: runner)
        let found = all.contains { Self.movesIn($0.entry) } ? logins.found() : []
        return all.map { e in
            let movesIn = Self.movesIn(e.entry)
            let folder = shown(e.folder)
            let close = " Close open chats in \(folder) first: a running chat can write the old entry back."
            let confirm: String
            if movesIn {
                let group = Self.group(of: e.name, in: e.folder, found: found)
                let folders = Self.folders(of: group, fallback: e.folder).map(shown)
                let places = group.map { $0.places.map(logins.describe) } ?? []
                confirm = "'\(e.name)' will move into Spillover's MCP logins and go only to \(folders.joined(separator: ", ")), for every account; "
                    + "it signs in once for all of them."
                    + (places.isEmpty ? "" : " It will be taken out of: \(places.joined(separator: "; ")).") + close
            } else {
                confirm = "'\(e.name)' will move out of \(folder) into your user setup. It will then load in every folder, "
                    + "for your normal setup and every account that shares MCP servers." + close
            }
            return LocalServer(
                name: e.name, folder: e.folder, kind: McpLogins.kind(e.entry), signsInOnce: movesIn,
                hint: "\(e.name) is set only for \(folder) in your normal setup and won't reach other accounts",
                confirm: confirm)
        }
    }

    /// The one server `name` (in `folder`, when given) names.
    public func find(_ name: String, folder: String? = nil) throws -> LocalServer {
        let named = local().filter { $0.name == name }
        guard !named.isEmpty else { throw ScopeError.unknown(name) }
        if let folder {
            let k = McpLogins.place(folder, env: env).key
            guard let one = named.first(where: { McpLogins.place($0.folder, env: env).key == k }) else { throw ScopeError.notInFolder(name, folder) }
            return one
        }
        guard named.count == 1 else { throw ScopeError.severalFolders(name, named.map { shown($0.folder) }) }
        return named[0]
    }

    // MARK: Sharing

    /// Makes `name` (in `folder`, when several folders set it) reach other accounts. The caller
    /// asks first, showing `LocalServer.confirm`.
    @discardableResult
    public func share(_ name: String, folder: String? = nil) throws -> Shared {
        let server = try find(name, folder: folder)
        let logins = McpLogins(env: env, runner: runner)
        if logins.normalSetupServers()[name] != nil { throw ScopeError.userClash(name) }
        if logins.servers().contains(where: { $0.name == name }) { throw ScopeError.loginClash(name) }
        guard let entry = entries().first(where: { $0.name == name && $0.folder == server.folder })?.entry else {
            throw ScopeError.unknown(name)
        }
        return server.signsInOnce
            ? try moveIn(server, logins: logins)
            : try moveToUser(server, entry: entry)
    }

    /// Through Spillover's MCP logins, only for the folders it was set for. It is added already
    /// limited to them, before any place is changed, so a failure later never widens it.
    private func moveIn(_ server: LocalServer, logins: McpLogins) throws -> Shared {
        guard let found = Self.group(of: server.name, in: server.folder, found: logins.found()) else {
            throw ScopeError.cantMoveIn(server.name)
        }
        let moved = try logins.share(found.id, as: server.name, initialFolders: Self.folders(of: found, fallback: server.folder))
        return .login(moved)
    }

    /// The McpLogins candidate that holds the normal setup's `name` in `folder`.
    static func group(of name: String, in folder: String, found: [McpLogins.Found]) -> McpLogins.Found? {
        found.first { $0.places.contains { $0.profile.isDefault && $0.folder == folder && $0.entryName == name } }
    }

    /// The folders a moved-in server goes to: every folder it was set for, in any account (a
    /// user-wide place elsewhere does not widen it).
    static func folders(of group: McpLogins.Found?, fallback: String) -> [String] {
        var out: [String] = []
        for f in (group?.places.compactMap(\.folder) ?? []) + [fallback] where !out.contains(f) { out.append(f) }
        return out
    }

    /// Into the user scope with Claude's own commands, run as the normal setup in the folder.
    private func moveToUser(_ server: LocalServer, entry: [String: Any]) throws -> Shared {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: server.folder, isDirectory: &isDir), isDir.boolValue else {
            throw ScopeError.folderGone(shown(server.folder))
        }
        guard let claude = ClaudeCLI(env: env, runner: runner).claudePath() else { throw ScopeError.claudeMissing }
        // Inside a Claude Code chat, `claude mcp add-json` refuses an entry on standard input
        // (the chat's permission prompt would not show it): say so before changing anything.
        if env.processEnv["CLAUDECODE"] != nil { throw ScopeError.insideClaude }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]), as: UTF8.self)
        var childEnv = ProfileEnvironment.apply(Profile.builtInDefault(), to: env.processEnv)
        childEnv["PWD"] = server.folder
        let directory = URL(fileURLWithPath: server.folder, isDirectory: true)
        let secrets = Self.values(entry) + [json]

        // The entry goes on standard input (`-`), never in the arguments: any local user can read
        // a process's arguments, and the entry can hold keys.
        // `--` before the name: a name starting with "-" stays a name.
        let add = runner.run(
            claude, ["mcp", "add-json", "-s", "user", "--", server.name, "-"], env: childEnv, timeout: 30, stdin: Data(json.utf8),
            directory: directory)
        guard add.succeeded else {
            let why = Self.safe(add.stderr + add.stdout, hiding: secrets, status: add.status)
            // Claude may have written the entry before it failed or was stopped at the timeout.
            if McpLogins(env: env, runner: runner).normalSetupServers()[server.name] != nil {
                throw ScopeError.removeFailed(
                    name: server.name, folder: shown(server.folder),
                    why: "Claude did not finish (\(add.timedOut ? "it timed out" : why)), but it had already added it for every folder")
            }
            throw ScopeError.addFailed(server.name, why)
        }
        let remove = runner.run(
            claude, ["mcp", "remove", "-s", "local", "--", server.name], env: childEnv, timeout: 30, stdin: nil, directory: directory)
        guard remove.succeeded else {
            throw ScopeError.removeFailed(
                name: server.name, folder: shown(server.folder),
                why: Self.safe(remove.stderr + remove.stdout, hiding: secrets, status: remove.status))
        }
        return .everywhere(server.name)
    }

    // MARK: Rules (tested)

    /// Spillover's MCP logins can take it: an http or sse server with an https address.
    static func movesIn(_ entry: [String: Any]) -> Bool {
        McpLogins.eligibleURL(entry) != nil || McpLogins.tokenEntry(entry) != nil
    }

    /// Every string inside an entry (commands, arguments, environment, headers, addresses).
    static func values(_ any: Any) -> [String] {
        switch any {
        case let s as String: return [s]
        case let a as [Any]: return a.flatMap(values)
        case let d as [String: Any]: return d.values.flatMap(values)
        default: return []
        }
    }

    /// Claude's message about a failure, without any line that repeats a value of the entry.
    static func safe(_ output: String, hiding secrets: [String], status: Int32) -> String {
        let hidden = secrets.filter { $0.count >= 3 }
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
            .filter { line in !hidden.contains { line.contains($0) } }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let text = Redaction.scrub(String(lines.joined(separator: " ").prefix(200)))
        return text.isEmpty ? "claude exited with status \(status)" : text
    }

    // MARK: Private

    private func entries() -> [(folder: String, name: String, entry: [String: Any])] {
        let file = AccountUsageFetcher(env: env).stateFile(for: Profile.builtInDefault())
        guard let data = try? Data(contentsOf: file),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        return McpLogins.folderEntries(obj).sorted { ($0.name, $0.folder) < ($1.name, $1.folder) }
    }

    private func shown(_ folder: String) -> String {
        let home = env.home.path
        return folder.hasPrefix(home + "/") ? "~" + folder.dropFirst(home.count) : folder
    }
}
