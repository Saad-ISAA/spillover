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
        case repeated = "settings-repeated"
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
            case .repeated: return "the settings it was started with (--settings) have the same name twice in one place"
            case .tooLong: return "the settings to start it with would be too long"
            case .notSaved: return "its settings could not be written"
            }
        }
    }

    /// The argument to add after Claude's own, or why there is none.
    static func argument(leavingOut names: [String], args: [String], cwd: String, executable: String, env: SBEnvironment) -> Result<String, Failure> {
        if let version = version(of: executable), version.lexicographicallyPrecedes(since) { return .failure(.init(.oldClaude)) }
        guard let given = given(in: args) else { return merged([:], names).flatMap(inline) }
        // As Claude tells them apart: braces around it is JSON, anything else a file.
        let text = given.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("{"), text.hasSuffix("}") {
            guard let settings = object(Data(text.utf8)) else { return .failure(.init(.unreadable)) }
            if repeats(Data(text.utf8), settings) { return .failure(.init(.repeated)) }
            return merged(settings, names).flatMap(inline)
        }
        let file = URL(fileURLWithPath: given, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true)).resolvingSymlinksInPath()
        guard !given.isEmpty, let about = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), about.isRegularFile == true,
            about.fileSize ?? .max <= 2 << 20, let text = try? Data(contentsOf: file), let settings = object(text)
        else { return .failure(.init(.unreadable)) }
        if repeats(text, settings) { return .failure(.init(.repeated)) }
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

    /// One argument can hold 128 KB on Linux; more would keep Claude from starting.
    private static func inline(_ data: Data) -> Result<String, Failure> {
        data.count < 100_000 ? .success("--settings=" + String(decoding: data, as: UTF8.self)) : .failure(.init(.tooLong))
    }

    /// Whether an object in the text has a name twice. Claude takes the last value, and what was
    /// read here holds only one of them, so merging could change a setting: the text then has more
    /// names than were read.
    static func repeats(_ text: Data, _ read: [String: JSONValue]) -> Bool {
        func count(_ v: JSONValue) -> Int {
            switch v {
            case .array(let all): return all.reduce(0) { $0 + count($1) }
            case .object(let all): return all.values.reduce(all.count) { $0 + count($1) }
            default: return 0
            }
        }
        // In valid JSON a colon outside a string follows a name, and nothing else has one.
        var names = 0, inString = false, escaped = false
        for byte in text {
            if escaped {
                escaped = false
            } else if inString {
                if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
            } else if byte == UInt8(ascii: "\"") {
                inString = true
            } else if byte == UInt8(ascii: ":") {
                names += 1
            }
        }
        return names != count(.object(read))
    }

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

    /// Whether the settings may hold a key: environment variables, headers, anything named like a
    /// key, and any text that speaks of one or looks like one (a rule or a hook can hold a whole
    /// command). It refuses rather too much. No check can know every key: one that looks like an
    /// ordinary word is not found (docs/threat-model.md).
    static func holdsKeys(_ value: JSONValue) -> Bool {
        switch value {
        case .array(let all): return all.contains(where: holdsKeys)
        case .object(let all):
            return all.contains { key, value in
                if looksLikeKey(key) || holdsKeys(value) { return true }
                if value == .object([:]) || value == .string("") || value == .null { return false }
                if case .bool = value { return false }
                return ["env", "headers"].contains(key.lowercased()) || speaksOfKey(key)
            }
        case .string(let text): return looksLikeKey(text) || speaksOfKey(text)
        default: return false
        }
    }

    private static func speaksOfKey(_ text: String) -> Bool {
        // Each part goes over a text once: none looks ahead without an end.
        let speaks = { (pattern: String) in text.range(of: pattern, options: .regularExpression) != nil }
        return speaks(
            #"(?i)auth(?!or)|authoriz|bearer|passw|passphrase|pass\s*=|(?<![a-z])(pass|pwd)(?![a-z])|sig(nature)?=|secret|credential|cookie|token|(api|private|access|signing|ssh|encryption)[ _-]?key|key\s*[=:]|://[^/\s]+@|(^|\s)(-u|--user)[ =]?\S+:"#)
            || speaks("(?i)mysql|mariadb") && speaks(#"(^|\s)-p\S"#)
    }

    /// A long run of letters and digits, or an id such as 8-4-4-4-12. The runs come first, in plain
    /// passes over the text: the patterns after them would take minutes for a very long one.
    private static func looksLikeKey(_ text: String) -> Bool {
        hasRun(text, with: "_+=-") { $0.count >= 40 }
            || hasRun(text, with: "_+=") { $0.count >= 20 && $0.digit }
            // As AWS makes them, with slashes. Most folders' paths are not this long and mixed.
            || hasRun(text, with: "/+") { $0.count == 40 && $0.digit && $0.upper && $0.lower }
            || Redaction.scrub(text) != text
            || text.range(of: #"[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}"#, options: .regularExpression) != nil
    }

    private struct Run { var count = 0, digit = false, upper = false, lower = false }

    /// Whether an unbroken run of letters, digits and `others` is one that `found` takes.
    private static func hasRun(_ text: String, with others: StaticString, _ found: (Run) -> Bool) -> Bool {
        let others = others.withUTF8Buffer { Array($0) }
        var run = Run()
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): run.digit = true
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): run.upper = true
            case UInt8(ascii: "a")...UInt8(ascii: "z"): run.lower = true
            default:
                if !others.contains(byte) {
                    if found(run) { return true }
                    run = Run()
                    continue
                }
            }
            run.count += 1
        }
        return found(run)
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
        let folder = copies(env)
        try SafeFS.ensureDir(folder)
        // The launcher becomes Claude and keeps its process id, so the name says whose copy it is.
        let file = folder.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)-\(String(format: "%016llx", stableHash(data))).json")
        try SafeFS.writeAtomic(data, to: file)
        removeUnused(env: env)
        return file
    }

    static func copies(_ env: SBEnvironment) -> URL { env.paths.root.appendingPathComponent("cache/chat-settings", isDirectory: true) }

    /// Removes the copies no running chat was started with: at once when no folder leaves anything
    /// out any more, otherwise after ten minutes. Claude Code 2.1.358 reads the file only as it
    /// starts, but nothing promises that, so a running chat keeps its copy.
    static func removeUnused(env: SBEnvironment, runner: CommandRunning = SystemCommandRunner()) {
        let fm = FileManager.default
        guard let all = try? fm.contentsOfDirectory(at: copies(env), includingPropertiesForKeys: nil), !all.isEmpty else { return }
        let none = !FolderServers(env: env).leavesAnyOut
        let ended = all.filter { file in
            if let pid = file.lastPathComponent.split(separator: "-").first.flatMap({ Int32($0) }), SessionControl.isRunning(pid) { return false }
            let made = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
            return none || made.map { $0 < Date(timeIntervalSinceNow: -600) } == true
        }
        guard !ended.isEmpty else { return }
        // A chat Claude itself started again, in the background say, has another process id but
        // still names the file. Without the list of processes nothing is removed.
        guard let ps = ["/bin/ps", "/usr/bin/ps"].first(where: fm.isExecutableFile) else { return }
        let running = runner.run(ps, ["-A", "-ww", "-o", "args="], env: nil, timeout: 10)
        guard running.succeeded, !running.stdout.isEmpty else { return }
        for file in ended {
            if running.stdout.contains(file.lastPathComponent) {
                // Not asked about again for ten minutes.
                try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            } else {
                try? fm.removeItem(at: file)
            }
        }
    }

    // MARK: Claude's version

    /// From where the program is (Claude's own installer, an editor's extension, Homebrew) or its
    /// npm package; nil when neither says. Claude is not run for it: that would hold up every start.
    static func version(of executable: String) -> [Int]? {
        let real = URL(fileURLWithPath: executable).resolvingSymlinksInPath()
        let pattern = #"(/claude/versions/|claude-code[-/@])(\d+\.\d+\.\d+)"#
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
