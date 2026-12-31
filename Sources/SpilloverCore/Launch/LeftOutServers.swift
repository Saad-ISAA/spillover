import Foundation

/// Starts a chat without the tool servers its folder leaves out: Claude's own `deniedMcpServers`,
/// in the settings given with `--settings`. A server on that list, from the user's setup, the
/// project, a plugin or `--mcp-config`, is not started; the rest of a plugin stays.
///
/// Claude takes only the last `--settings`, and Orca and editors pass their own, so theirs go into
/// it whole. When that can't be done safely the chat starts as usual, with every server, and the
/// launch log says why (`Doctor` shows it).
enum LeftOutServers {
    /// The oldest Claude Code this was seen to work with. 2.1.150 ignores the list in `--settings`,
    /// and 2.1.169 starts plugins' servers all the same.
    static let since = [2, 1, 195]

    enum Obstacle: String, CaseIterable {
        case oldClaude = "old-claude"
        case unreadable = "settings-unreadable"
        case otherList = "settings-list"
        case keys = "settings-keys"
        case relative = "settings-relative"
        case tooLong = "settings-too-long"
        case notSaved = "settings-not-saved"

        /// After "started with every tool server, because".
        var why: String {
            switch self {
            case .oldClaude: return "its Claude Code is older than \(LeftOutServers.since.map(String.init).joined(separator: ".")). Update Claude Code"
            case .unreadable: return "the settings it was started with (--settings) can't be read"
            case .otherList: return "the settings it was started with (--settings) have a deniedMcpServers that is not a list"
            case .keys: return "the settings file it was started with (--settings) can hold keys, and Spillover makes no copy of those"
            case .relative: return "the settings file it was started with (--settings) has rules that depend on where the file is"
            case .tooLong: return "the settings it was started with (--settings) are too long to add to"
            case .notSaved: return "its settings could not be written"
            }
        }
    }

    /// The argument to add after Claude's own, or why there is none.
    static func argument(leavingOut names: [String], args: [String], cwd: String, executable: String, env: SBEnvironment) -> Result<String, Failure> {
        if let version = version(of: executable), version.lexicographicallyPrecedes(since) { return .failure(.init(.oldClaude)) }
        guard let given = given(in: args) else { return merged([:], names).map(inline) }
        // As Claude tells them apart: braces around it is JSON, anything else a file.
        let text = given.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("{"), text.hasSuffix("}") {
            guard let settings = object(Data(text.utf8)) else { return .failure(.init(.unreadable)) }
            return merged(settings, names).flatMap { data in
                // One argument can hold 128 KB on Linux; more would keep Claude from starting.
                data.count < 100_000 ? .success(inline(data)) : .failure(.init(.tooLong))
            }
        }
        let file = URL(fileURLWithPath: given, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true))
        guard !given.isEmpty, let about = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), about.isRegularFile == true,
            about.fileSize ?? .max <= 2 << 20, let settings = (try? Data(contentsOf: file)).flatMap(object)
        else { return .failure(.init(.unreadable)) }
        if holdsKeys(.object(settings)) { return .failure(.init(.keys)) }
        if dependsOnPlace(settings) { return .failure(.init(.relative)) }
        // Not on the command line, which other users can read: in an owner-only file.
        return merged(settings, names).flatMap { data in
            guard let copy = try? save(data, env: env) else { return .failure(.init(.notSaved)) }
            return .success("--settings=\(copy.path)")
        }
    }

    struct Failure: Error, Equatable {
        let obstacle: Obstacle
        init(_ o: Obstacle) { obstacle = o }
    }

    // MARK: Settings

    private static func object(_ data: Data) -> [String: JSONValue]? {
        guard case .object(let o)? = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        return o
    }

    private static func inline(_ data: Data) -> String { "--settings=" + String(decoding: data, as: UTF8.self) }

    private static func merged(_ settings: [String: JSONValue], _ names: [String]) -> Result<Data, Failure> {
        var settings = settings
        var list: [JSONValue] = []
        switch settings["deniedMcpServers"] {
        case nil, .null?: break
        case .array(let own)?: list = own
        default: return .failure(.init(.otherList))
        }
        for name in names {
            let entry = JSONValue.object(["serverName": .string(name)])
            if !list.contains(entry) { list.append(entry) }
        }
        settings["deniedMcpServers"] = .array(list)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(JSONValue.object(settings)) else { return .failure(.init(.unreadable)) }
        return .success(data)
    }

    /// The last `--settings` Claude would read; another option's value is not taken for one.
    static func given(in args: [String]) -> String? {
        var found: String?
        var i = 0
        while i < args.count, args[i] != "--" {
            if args[i].hasPrefix("--settings=") {
                found = String(args[i].dropFirst("--settings=".count))
            } else if LaunchPlanner.oneValueOptions.contains(args[i]) {
                i += 1
                if args[i - 1] == "--settings" { found = i < args.count ? args[i] : "" }
            }
            i += 1
        }
        return found
    }

    /// Environment variables, headers and anything named like a key.
    static func holdsKeys(_ value: JSONValue) -> Bool {
        switch value {
        case .array(let all): return all.contains(where: holdsKeys)
        case .object(let all):
            return all.contains { key, value in
                if holdsKeys(value) { return true }
                if value == .object([:]) || value == .string("") || value == .null { return false }
                if case .bool = value { return false }
                let k = key.lowercased()
                return ["env", "headers"].contains(k) || ["apikey", "api_key", "token", "secret", "password", "credential"].contains { k.contains($0) }
            }
        default: return false
        }
    }

    /// Claude reads a rule such as `Edit(/src/**)`, and the sandbox's folders, from the place of
    /// the settings file: a copy elsewhere would mean something else.
    static func dependsOnPlace(_ settings: [String: JSONValue]) -> Bool {
        if case .object(let sandbox)? = settings["sandbox"], sandbox["filesystem"] != nil { return true }
        guard case .object(let permissions)? = settings["permissions"] else { return false }
        return permissions.values.contains { value in
            guard case .array(let rules) = value else { return false }
            return rules.contains { rule in
                guard case .string(let r) = rule else { return false }
                return r.range(of: #"\(!?/(?!/)"#, options: .regularExpression) != nil
            }
        }
    }

    private static func save(_ data: Data, env: SBEnvironment) throws -> URL {
        let folder = env.paths.root.appendingPathComponent("cache/chat-settings", isDirectory: true)
        try SafeFS.ensureDir(folder)
        let fm = FileManager.default
        let file = folder.appendingPathComponent(String(format: "%016llx.json", stableHash(data)))
        try SafeFS.writeAtomic(data, to: file)
        // Copies no chat was started with for a month.
        for old in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            guard let at = try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                at < Date(timeIntervalSinceNow: -30 * 86400)
            else { continue }
            try? fm.removeItem(at: old)
        }
        return file
    }

    // MARK: Claude's version

    /// From where the program is (Claude's own installer, an editor's extension, Homebrew) or its
    /// npm package; nil when neither says. Claude is not run for it: that would hold up every start.
    static func version(of executable: String) -> [Int]? {
        let real = URL(fileURLWithPath: executable).resolvingSymlinksInPath()
        let pattern = #"(/versions/|claude-code[-/@])(\d+\.\d+\.\d+)"#
        if let found = real.path.range(of: pattern, options: .regularExpression) {
            return numbers(real.path[found])
        }
        struct Package: Decodable { let name: String?; let version: String? }
        var folder = real.deletingLastPathComponent()
        for _ in 0..<3 {
            if let data = try? Data(contentsOf: folder.appendingPathComponent("package.json")),
                let package = try? JSONDecoder().decode(Package.self, from: data), package.name?.hasPrefix("@anthropic-ai/claude-code") == true
            {
                return package.version.flatMap(numbers)
            }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    private static func numbers(_ text: some StringProtocol) -> [Int]? {
        let text = String(text)
        guard let r = text.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression) else { return nil }
        return text[r].split(separator: ".").compactMap { Int($0) }
    }

    // MARK: Telling

    static let startedWithout = "+servers-left-out", startedWithAll = "+all-servers:"

    /// Folders whose last chat got every server although the folder leaves some out, and why.
    static func problems(env: SBEnvironment) -> [(folder: String, why: String)] {
        let choices = FolderServers(env: env).choices()
        guard !choices.folders.isEmpty else { return [] }
        var seen = Set<String>(), out: [(String, String)] = []
        for line in LaunchLog(env: env).tail(500).reversed() {
            guard line.contains(startedWithout) || line.contains(startedWithAll), let at = line.range(of: " cwd=") else { continue }
            let folder = String(line[at.upperBound...])
            guard seen.insert(folder).inserted, let mark = line[..<at.lowerBound].range(of: startedWithAll),
                choices.choice(for: folder)?.leaveOut.isEmpty == false
            else { continue }
            let code = line[mark.upperBound..<at.lowerBound].prefix { $0 != "+" && $0 != " " }
            if let o = Obstacle(rawValue: String(code)) { out.append((folder, o.why)) }
        }
        return Array(out.prefix(10))
    }
}
