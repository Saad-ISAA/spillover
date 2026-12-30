#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// A Claude process running right now, as seen from outside.
public struct RunningSession: Equatable, Sendable, Identifiable {
    public let pid: Int32
    public let executable: String
    public let cwd: String?
    /// `CLAUDE_CONFIG_DIR` of the process (nil = unset, i.e. Claude's default directory).
    public let configDir: String?
    /// Set when the session was started through Spillover's launcher.
    public let spilloverProfile: String?
    public let startedAt: Date?
    /// The conversation this process holds: the one its arguments name (`--resume`,
    /// `--session-id`), or for an Orca chat the one Claude records for it now (see
    /// `SessionScanner.currentConversation`).
    public let conversationId: String?
    /// The conversation its arguments name. It never changes while the process runs, so it is
    /// part of the process's identity (`SessionControl.isSameChat`), unlike `conversationId`.
    public let argumentsConversationId: String?
    /// The Herdr terminal the process runs in, when it runs in one.
    public let herdr: HerdrTerminal?
    /// The Orca chat the process belongs to, when Orca started it.
    public let orca: OrcaChat?
    /// The account a tier chat was started on when its folder lets it use any of the owner's
    /// accounts (`Delegates.chatAccountKey`): it is that account's chat, wherever its folder points.
    public var chatAccount: String? = nil
    public var id: Int32 { pid }

    /// The editor whose Claude extension started this process (nil for terminal sessions).
    public var editor: Editor? { Editor.hosting(executable: executable) }

    public init(
        pid: Int32, executable: String, cwd: String?, configDir: String?, spilloverProfile: String?,
        startedAt: Date?, conversationId: String? = nil, herdr: HerdrTerminal? = nil, orca: OrcaChat? = nil,
        argumentsConversationId: String?? = nil
    ) {
        self.pid = pid
        self.executable = executable
        self.cwd = cwd
        self.configDir = configDir
        self.spilloverProfile = spilloverProfile
        self.startedAt = startedAt
        self.conversationId = conversationId
        self.argumentsConversationId = argumentsConversationId ?? conversationId
        self.herdr = herdr
        self.orca = orca
    }

    /// The same process, holding `conversationId` instead.
    public func with(conversationId: String?) -> RunningSession {
        var s = RunningSession(
            pid: pid, executable: executable, cwd: cwd, configDir: configDir, spilloverProfile: spilloverProfile,
            startedAt: startedAt, conversationId: conversationId, herdr: herdr, orca: orca,
            argumentsConversationId: .some(argumentsConversationId))
        s.chatAccount = chatAccount
        return s
    }
}

/// A running session compared with what the folder's assignment says today.
public struct SessionAssessment: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable {
        /// Running on the account its folder is assigned to (or Default for unassigned folders).
        case matches
        /// The folder's assignment changed after this session started: restart it to switch.
        case stale(expected: String)
        /// The folder's assignment cannot be honoured; new sessions there are refused.
        case refusedNow
        /// Started with a config directory Spillover does not know.
        case unknownAccount
        /// A short background run (a plugin or tool) in a temporary folder. It keeps the account
        /// of the chat that started it and is never moved.
        case background
    }

    public let session: RunningSession
    /// Profile id the session is actually running on (nil when unknown).
    public let actualProfileId: String?
    public let state: State

    public var id: Int32 { session.pid }
}

/// Lists running Claude processes of the current user and reads exactly eight environment
/// variables from each (`CLAUDE_CONFIG_DIR`, `SPILLOVER_PROFILE`, the Herdr terminal's
/// `HC_TERMINAL_ID` and `HC_TERMINAL_SOCKET`, Orca's `ORCA_AGENT_SESSION_ID` and
/// `ORCA_STRUCTURED_SESSION`, and `SPILLOVER_DELEGATE_RUN`, which marks a delegated run: that is
/// never a chat, so it is never listed, moved, resumed or stopped; and `SPILLOVER_CHAT_ACCOUNT`, the
/// account a tier chat was started on), its working directory, the conversation id in its arguments and the
/// few flags in `RunningSession.resumeFlagNames`. Every other environment variable and argument
/// is discarded while parsing and never stored. Of its parent processes only the names and
/// program paths are read, to tell whether Orca started it. For an Orca chat, Claude's own record
/// of the process (`<config>/sessions/<pid>.json`) is read for its pid, start and conversation id
/// only.
public struct SessionScanner {
    static let keptVariables: Set<String> = Set([ProfileEnvironment.configDirKey, ProfileEnvironment.profileKey, Delegates.runMarker, Delegates.chatAccountKey])
        .union(Herdr.keptVariables)
        .union(Orca.keptVariables)

    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    public func scan() -> [RunningSession] {
        Self.allPIDs().compactMap(Self.session(pid:))
            .map { currentConversation($0) }
            .sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
    }

    /// An Orca chat's conversation as Claude records it for the process now (see
    /// `ConversationID.current`): after a `/clear` the process holds another conversation than
    /// its arguments name. The arguments stay the answer when there is no such record.
    func currentConversation(_ session: RunningSession, procStart: String?? = nil) -> RunningSession {
        guard session.orca?.isChat == true else { return session }
        let dir = URL(fileURLWithPath: session.configDir ?? env.paths.defaultClaudeDir.path, isDirectory: true)
        let file = dir.appendingPathComponent("sessions/\(session.pid).json")
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber,
            size.intValue < 64 * 1024, let data = try? Data(contentsOf: file),
            let id = ConversationID.current(
                registry: data, pid: session.pid, procStart: procStart ?? Self.procStart(session.pid), started: session.startedAt),
            id != session.conversationId
        else { return session }
        return session.with(conversationId: id)
    }

    /// Linux: field 22 of `/proc/<pid>/stat` (the start in clock ticks after boot), as Claude
    /// records it. Elsewhere nil.
    static func procStart(_ pid: Int32) -> String? {
        #if os(Linux)
        guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8) else { return nil }
        return procStart(stat: stat)
        #else
        return nil
        #endif
    }

    /// Pure rule (tested): field 22 of a `/proc/<pid>/stat` line (counted after the name's last `)`).
    static func procStart(stat: String) -> String? {
        guard let close = stat.lastIndex(of: ")") else { return nil }
        let rest = stat[stat.index(after: close)...].split(separator: " ")
        return rest.count > 19 ? String(rest[19]) : nil
    }

    /// The Claude session running as `pid` right now, if it is one of this user's.
    static func session(pid: Int32) -> RunningSession? {
        guard pid > 0, let path = executablePath(pid), isClaudeExecutable(path) else { return nil }
        guard let info = basicInfo(pid), info.uid == getuid() else { return nil }
        #if os(Linux)
        guard let parsed = procFiles(pid) else { return nil }
        #else
        guard let args = procArgs(pid) else { return nil }
        let parsed = parseProcArgs(args)
        #endif
        guard isChat(argv: Array(parsed.argv.dropFirst()), environment: parsed.env) else { return nil }
        var session = RunningSession(
            pid: pid, executable: path, cwd: workingDirectory(pid),
            configDir: parsed.env[ProfileEnvironment.configDirKey],
            spilloverProfile: parsed.env[ProfileEnvironment.profileKey],
            startedAt: info.started, conversationId: ConversationID.of(args: Array(parsed.argv.dropFirst())),
            herdr: Herdr.terminal(in: parsed.env),
            orca: Orca.chat(environment: parsed.env, ancestors: ancestors(of: pid)))
        session.chatAccount = parsed.env[Delegates.chatAccountKey].flatMap { $0.isEmpty ? nil : $0 }
        return session
    }

    /// Who runs `pid`, since when, and its arguments. Nil when there is no such process.
    static func facts(of pid: Int32) -> ProcessFacts? {
        guard pid > 0 else { return nil }
        #if os(Linux)
        var st = stat()
        guard stat("/proc/\(pid)", &st) == 0, let start = procText("/proc/\(pid)/stat").flatMap(procStart(stat:)) else { return nil }
        let argv = procFile("/proc/\(pid)/cmdline").map { parseProcFiles(cmdline: [UInt8]($0), environ: []).argv } ?? []
        return ProcessFacts(start: start, uid: st.st_uid, argv: argv.isEmpty ? nil : argv)
        #else
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let began = info.kp_proc.p_un.__p_starttime
        let argv = procArgs(pid).map { parseProcArgs($0).argv } ?? []
        return ProcessFacts(
            start: "\(began.tv_sec).\(began.tv_usec)", uid: info.kp_eproc.e_ucred.cr_uid, argv: argv.isEmpty ? nil : argv)
        #endif
    }

    /// A running process's arguments, without its own name. Nil when they can't be read.
    static func arguments(of pid: Int32) -> [String]? {
        #if os(Linux)
        guard let parsed = procFiles(pid) else { return nil }
        #else
        guard let args = procArgs(pid) else { return nil }
        let parsed = parseProcArgs(args)
        #endif
        return Array(parsed.argv.dropFirst())
    }

    /// The Claude that started `pid`, directly or through a shell. When its arguments can't be read
    /// it has none.
    static func claudeAbove(_ pid: Int32) -> OpsLimit.Chat? {
        var seen: Set<Int32> = [pid]
        var current = pid
        while let parent = parentInfo(current)?.ppid, parent > 1, seen.insert(parent).inserted {
            if let path = executablePath(parent), isClaudeExecutable(path) {
                return OpsLimit.Chat(pid: parent, args: arguments(of: parent) ?? [])
            }
            current = parent
        }
        return nil
    }

    /// `pid` was started by `ancestor`, directly or through others that still run.
    static func descends(_ pid: Int32, from ancestor: Int32) -> Bool {
        var seen: Set<Int32> = [pid]
        var current = pid
        while let parent = parentInfo(current)?.ppid, parent > 1, seen.insert(parent).inserted {
            if parent == ancestor { return true }
            current = parent
        }
        return false
    }

    /// The processes above `pid`, nearest first, up to `limit` of them (init and launchd are not
    /// included).
    static func ancestors(of pid: Int32, limit: Int = 12) -> [ProcessAncestor] {
        ancestors(of: pid, limit: limit, parent: parentInfo)
    }

    /// Pure walk (tested with a fake process tree): follows `parent` from `pid` upwards.
    static func ancestors(
        of pid: Int32, limit: Int, parent: (Int32) -> (ppid: Int32, name: String, path: String?)?
    ) -> [ProcessAncestor] {
        var out: [ProcessAncestor] = []
        var seen: Set<Int32> = [pid]
        var current = pid
        while out.count < limit, let info = parent(current), info.ppid > 1, seen.insert(info.ppid).inserted {
            guard let up = parent(info.ppid) else { break }
            out.append(ProcessAncestor(name: up.name, path: up.path))
            current = info.ppid
        }
        return out
    }

    /// Compare each running session with today's assignments.
    public func assess(_ sessions: [RunningSession]) -> [SessionAssessment] {
        let profiles = (try? ProfileStore(env: env).all()) ?? [Profile.builtInDefault()]
        let resolver = Resolver(env: env)
        let policy = AutoPolicyStore(env: env).current()
        let usage = UsageStore(env: env)
        return sessions.map { s in
            let actual = Self.profileId(for: s, profiles: profiles, caseInsensitive: env.caseInsensitivePaths)
            guard let cwd = s.cwd else {
                return SessionAssessment(session: s, actualProfileId: actual, state: actual == nil ? .unknownAccount : .matches)
            }
            if isTemporaryFolder(cwd) {
                return SessionAssessment(session: s, actualProfileId: actual, state: .background)
            }
            // A tier chat started on the account it names is that account's chat, wherever its
            // folder points: never moved back as misplaced.
            // Except in a folder whose Auto is limited to other accounts.
            if let pinned = s.chatAccount, pinned == actual, resolver.autoAccounts(cwd: cwd)?.accounts.contains(where: { $0.id == pinned }) != false {
                return SessionAssessment(session: s, actualProfileId: actual, state: .matches)
            }
            let expected: String
            switch resolver.resolve(cwd: cwd) {
            case .refused:
                return SessionAssessment(session: s, actualProfileId: actual, state: .refusedNow)
            case .unrouted:
                expected = Profile.defaultID
            case .routed(let p, let route):
                // Auto folders: a chat stays where it is until its account is full, unless the
                // folder's Auto does not use that account: then it is misplaced now.
                if route.profileId == Profile.autoID, let actual, route.autoAccounts?.contains(actual) != false,
                    !policy.isFull(usage.load(profileId: actual))
                {
                    return SessionAssessment(session: s, actualProfileId: actual, state: .matches)
                }
                expected = limitedTarget(route, actual: actual, cwd: cwd, resolver: resolver) ?? p.id
            }
            guard let actual else {
                return SessionAssessment(session: s, actualProfileId: nil, state: .unknownAccount)
            }
            return SessionAssessment(
                session: s, actualProfileId: actual, state: actual == expected ? .matches : .stale(expected: expected))
        }
    }

    /// In a folder whose Auto is limited to some accounts, the one this chat itself may move to: the
    /// folder's own may be an organization account that takes new chats only. Nil: no such account.
    private func limitedTarget(_ route: Route, actual: String?, cwd: String, resolver: Resolver) -> String? {
        guard route.autoAccounts != nil, let actual,
            case .routed(let p, _) = resolver.resolve(cwd: cwd, preferring: actual, record: false)
        else { return nil }
        return p.id
    }

    /// Claude processes that are not chats: the Chrome extension's native host, commands such as
    /// `claude mcp serve` or `claude auth status`, and delegated runs (`Delegates.runMarker`).
    static func isChat(argv: [String], environment: [String: String]) -> Bool {
        environment[Delegates.runMarker] == nil && isChat(argv: argv)
    }

    static func isChat(argv: [String]) -> Bool {
        if argv.contains("--chrome-native-host") { return false }
        let services: Set<String> = ["mcp", "auth", "doctor", "update", "install", "setup-token", "plugin", "config"]
        if let first = argv.first, !first.hasPrefix("-"), services.contains(first) { return false }
        return true
    }

    /// Temporary folders, where plugins and tools run short background Claude jobs.
    func isTemporaryFolder(_ path: String) -> Bool {
        env.temporaryFolders.contains { !$0.isEmpty && path.hasPrefix($0) }
    }

    public static func profileId(for s: RunningSession, profiles: [Profile], caseInsensitive: Bool) -> String? {
        guard let dir = s.configDir, !dir.isEmpty else { return Profile.defaultID }
        let key = PathNormalizer.normalize(dir, caseInsensitive: caseInsensitive)?.key
        return profiles.first { p in
            guard let pd = p.configDir else { return false }
            return PathNormalizer.normalize(pd, caseInsensitive: caseInsensitive)?.key == key
        }?.id
    }

    /// Editor-bundled binaries are named `claude`; the native installer runs versioned files
    /// such as `~/.local/share/claude/versions/2.1.266`.
    static func isClaudeExecutable(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if name == "claude" { return true }
        let parent = (path as NSString).deletingLastPathComponent
        return (parent as NSString).lastPathComponent == "versions"
            && ((parent as NSString).deletingLastPathComponent as NSString).lastPathComponent == "claude"
    }

    // MARK: Parsing (pure, tested)

    /// Parse a `KERN_PROCARGS2` buffer: argc, exec path, padding, argv, then environment strings.
    /// Only `keptVariables` survive.
    static func parseProcArgs(_ buffer: [UInt8]) -> (argv: [String], env: [String: String]) {
        guard buffer.count >= 4 else { return ([], [:]) }
        let argc = Int(buffer[0]) | Int(buffer[1]) << 8 | Int(buffer[2]) << 16 | Int(buffer[3]) << 24
        var i = 4
        // exec path
        while i < buffer.count && buffer[i] != 0 { i += 1 }
        // padding NULs
        while i < buffer.count && buffer[i] == 0 { i += 1 }

        func nextString() -> String? {
            guard i < buffer.count else { return nil }
            let start = i
            while i < buffer.count && buffer[i] != 0 { i += 1 }
            let s = String(decoding: buffer[start..<i], as: UTF8.self)
            i += 1
            return s
        }

        var argv: [String] = []
        for _ in 0..<max(0, argc) {
            guard let a = nextString() else { break }
            argv.append(a)
        }
        var env: [String: String] = [:]
        while let entry = nextString(), !entry.isEmpty {
            guard let eq = entry.firstIndex(of: "=") else { continue }
            let key = String(entry[..<eq])
            if keptVariables.contains(key) {
                env[key] = String(entry[entry.index(after: eq)...])
            }
        }
        return (argv, env)
    }

    /// Parse Linux `/proc/<pid>/cmdline` and `/proc/<pid>/environ`: NUL-separated strings.
    /// `cmdline` starts with argv[0], like the argv `parseProcArgs` returns. Only `keptVariables`
    /// survive.
    static func parseProcFiles(cmdline: [UInt8], environ: [UInt8]) -> (argv: [String], env: [String: String]) {
        func strings(_ bytes: [UInt8]) -> [String] {
            bytes.split(separator: 0, omittingEmptySubsequences: false)
                .map { String(decoding: $0, as: UTF8.self) }
        }
        var argv = strings(cmdline)
        // cmdline ends with a NUL, which leaves one empty string after the last argument.
        if argv.last == "" { argv.removeLast() }
        var env: [String: String] = [:]
        for entry in strings(environ) where !entry.isEmpty {
            guard let eq = entry.firstIndex(of: "=") else { continue }
            let key = String(entry[..<eq])
            if keptVariables.contains(key) {
                env[key] = String(entry[entry.index(after: eq)...])
            }
        }
        return (argv, env)
    }

    /// Start time from `/proc/<pid>/stat` (field 22, clock ticks after boot) and the boot time
    /// (`btime` in `/proc/stat`). The command name (field 2) may contain spaces and parentheses,
    /// so fields are counted after its last `)`.
    static func linuxStartTime(stat: String, bootTime: TimeInterval, ticksPerSecond: Double) -> Date? {
        guard ticksPerSecond > 0, let close = stat.lastIndex(of: ")") else { return nil }
        let rest = stat[stat.index(after: close)...].split(separator: " ")
        // rest[0] is field 3 (state), so field 22 is rest[19].
        guard rest.count > 19, let ticks = Double(rest[19]) else { return nil }
        return Date(timeIntervalSince1970: bootTime + ticks / ticksPerSecond)
    }

    /// Pure rule (tested): the short name (field 2, which may hold spaces and parentheses) and
    /// the parent pid (field 4) of a `/proc/<pid>/stat` line.
    static func parseStat(_ stat: String) -> (name: String, ppid: Int32)? {
        guard let open = stat.firstIndex(of: "("), let close = stat.lastIndex(of: ")"), open < close else { return nil }
        let name = String(stat[stat.index(after: open)..<close])
        let rest = stat[stat.index(after: close)...].split(separator: " ")
        guard rest.count > 1, let ppid = Int32(rest[1]) else { return nil }
        return (name, ppid)
    }

    /// `btime` from the contents of `/proc/stat`.
    static func linuxBootTime(procStat: String) -> TimeInterval? {
        for line in procStat.split(separator: "\n") where line.hasPrefix("btime ") {
            return TimeInterval(line.dropFirst("btime ".count).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

#if os(Linux)
    // MARK: Linux (/proc)

    private static func allPIDs() -> [Int32] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []
        return entries.compactMap { Int32($0) }.filter { $0 > 0 }
    }

    /// Path of the program running as `pid` (nil when it cannot be read).
    public static func executable(of pid: Int32) -> String? { executablePath(pid) }

    private static func readLink(_ path: String) -> String? {
        guard var target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return nil }
        // A program replaced on disk while running shows as "<path> (deleted)".
        if target.hasSuffix(" (deleted)") { target.removeLast(" (deleted)".count) }
        return target.isEmpty ? nil : target
    }

    private static func executablePath(_ pid: Int32) -> String? {
        readLink("/proc/\(pid)/exe")
    }

    /// Reads a /proc file to its end. procfs files report a size of 0 and can change while being
    /// read, which Foundation's file readers do not handle (they can crash), so this reads in
    /// fixed chunks until end of file.
    static func procFile(_ path: String) -> Data? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { return data }
            data.append(contentsOf: buffer[0..<n])
        }
    }

    private static func procText(_ path: String) -> String? {
        procFile(path).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func basicInfo(_ pid: Int32) -> (uid: uid_t, started: Date?)? {
        var st = stat()
        guard stat("/proc/\(pid)", &st) == 0 else { return nil }
        var started: Date?
        if let statLine = procText("/proc/\(pid)/stat"),
           let procStat = procText("/proc/stat"),
           let boot = linuxBootTime(procStat: procStat) {
            started = linuxStartTime(stat: statLine, bootTime: boot, ticksPerSecond: Double(sysconf(Int32(_SC_CLK_TCK))))
        }
        return (st.st_uid, started)
    }

    /// Arguments and the kept environment variables of `pid`. `environ` is readable only for
    /// this user's own processes, which `session(pid:)` has already checked.
    private static func procFiles(_ pid: Int32) -> (argv: [String], env: [String: String])? {
        guard let cmdline = procFile("/proc/\(pid)/cmdline"), !cmdline.isEmpty,
              let environ = procFile("/proc/\(pid)/environ")
        else { return nil }
        return parseProcFiles(cmdline: [UInt8](cmdline), environ: [UInt8](environ))
    }

    private static func workingDirectory(_ pid: Int32) -> String? {
        readLink("/proc/\(pid)/cwd")
    }

    /// Parent pid and short name from `/proc/<pid>/stat`, and the program path.
    private static func parentInfo(_ pid: Int32) -> (ppid: Int32, name: String, path: String?)? {
        guard let stat = procText("/proc/\(pid)/stat") else { return nil }
        return parseStat(stat).map { ($0.ppid, $0.name, executablePath(pid)) }
    }
#else
    // MARK: Darwin

    private static func allPIDs() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 32)
        let filled = pids.withUnsafeMutableBytes { raw in
            proc_listallpids(raw.baseAddress, Int32(raw.count))
        }
        return Array(pids.prefix(Int(max(0, filled))))
    }

    /// Path of the program running as `pid` (nil when it cannot be read).
    public static func executable(of pid: Int32) -> String? { executablePath(pid) }

    private static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard n > 0 else { return nil }
        return String(cString: buffer)
    }

    private static func basicInfo(_ pid: Int32) -> (uid: uid_t, started: Date?)? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let tv = info.kp_proc.p_un.__p_starttime
        let started = tv.tv_sec > 0 ? Date(timeIntervalSince1970: TimeInterval(tv.tv_sec)) : nil
        return (info.kp_eproc.e_ucred.cr_uid, started)
    }

    /// Parent pid, short name and program path, from the kernel's process table.
    private static func parentInfo(_ pid: Int32) -> (ppid: Int32, name: String, path: String?)? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let name = withUnsafePointer(to: &info.kp_proc.p_comm) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) { String(cString: $0) }
        }
        return (info.kp_eproc.e_ppid, name, executablePath(pid))
    }

    private static func procArgs(_ pid: Int32) -> [UInt8]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return Array(buffer.prefix(size))
    }

    private static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafePointer(to: &info.pvi_cdir.vip_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }
#endif
}
