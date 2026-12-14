#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// How Orca runs on this computer, so Spillover can stop it before changing its settings and start
/// it again after.
public protocol OrcaServiceControl: Sendable {
    /// In words, for messages: "the systemd user unit orca-serve", or nil when Spillover cannot
    /// stop and start Orca here.
    var name: String? { get }
    func isRunning() -> Bool
    func stop() throws
    func start() throws
    /// What Orca's service wrote to its log since `since` (empty when it has no log Spillover
    /// can read).
    func log(since: Date) -> String
}

public struct OrcaServiceError: Error, Equatable, LocalizedError {
    public let text: String
    public init(_ text: String) { self.text = text }
    public var errorDescription: String? { text }
}

/// Orca's server run as the systemd user unit `orca-serve` (Linux).
public struct SystemdOrcaService: OrcaServiceControl {
    public static let unit = "orca-serve"
    private let runner: CommandRunning
    private let processEnv: [String: String]

    public init(runner: CommandRunning = SystemCommandRunner(), processEnv: [String: String]) {
        self.runner = runner
        self.processEnv = processEnv
    }

    /// The unit when systemd knows it, else nil.
    public static func detect(runner: CommandRunning = SystemCommandRunner(), processEnv: [String: String]) -> SystemdOrcaService? {
        guard let systemctl = tool("systemctl") else { return nil }
        let r = runner.run(systemctl, ["--user", "cat", unit], env: processEnv, timeout: 15)
        return r.succeeded ? SystemdOrcaService(runner: runner, processEnv: processEnv) : nil
    }

    public var name: String? { "the systemd user unit \(Self.unit)" }

    public func isRunning() -> Bool {
        guard let systemctl = Self.tool("systemctl") else { return false }
        return runner.run(systemctl, ["--user", "is-active", Self.unit], env: processEnv, timeout: 15)
            .stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "active"
    }

    public func stop() throws { try systemctl("stop") }
    public func start() throws { try systemctl("start") }

    public func log(since: Date) -> String {
        guard let journalctl = Self.tool("journalctl") else { return "" }
        let r = runner.run(
            journalctl, ["--user", "-u", Self.unit, "--since", "@\(Int(since.timeIntervalSince1970))", "--no-pager", "-o", "cat"],
            env: processEnv, timeout: 20)
        return r.stdout
    }

    private func systemctl(_ verb: String) throws {
        guard let systemctl = Self.tool("systemctl") else { throw OrcaServiceError("systemctl was not found.") }
        let r = runner.run(systemctl, ["--user", verb, Self.unit], env: processEnv, timeout: 150)
        guard r.succeeded else {
            let why = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw OrcaServiceError("systemctl --user \(verb) \(Self.unit) failed: \(r.timedOut ? "timed out" : Redaction.scrub(why))")
        }
    }

    static func tool(_ name: String) -> String? {
        ["/usr/bin/\(name)", "/bin/\(name)"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// Orca's server run by launchd from a launch agent whose file name mentions Orca (macOS).
public struct LaunchdOrcaService: OrcaServiceControl {
    public let label: String
    public let plist: URL
    private let runner: CommandRunning

    public init(label: String, plist: URL, runner: CommandRunning = SystemCommandRunner()) {
        self.label = label
        self.plist = plist
        self.runner = runner
    }

    /// The first `~/Library/LaunchAgents/*orca*.plist`, when there is one.
    public static func detect(home: URL, runner: CommandRunning = SystemCommandRunner()) -> LaunchdOrcaService? {
        let dir = home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        guard let file = names.first(where: { $0.lowercased().contains("orca") && $0.hasSuffix(".plist") }) else { return nil }
        return LaunchdOrcaService(label: String(file.dropLast(".plist".count)), plist: dir.appendingPathComponent(file), runner: runner)
    }

    public var name: String? { "the launch agent \(label)" }
    private var domain: String { "gui/\(getuid())" }

    public func isRunning() -> Bool {
        let r = runner.run("/bin/launchctl", ["print", "\(domain)/\(label)"], env: nil, timeout: 15)
        return r.succeeded && r.stdout.contains("state = running")
    }

    public func stop() throws {
        let r = runner.run("/bin/launchctl", ["bootout", "\(domain)/\(label)"], env: nil, timeout: 150)
        guard r.succeeded || !isRunning() else { throw OrcaServiceError("launchctl bootout \(label) failed.") }
    }

    public func start() throws {
        let r = runner.run("/bin/launchctl", ["bootstrap", domain, plist.path], env: nil, timeout: 60)
        guard r.succeeded || isRunning() else { throw OrcaServiceError("launchctl bootstrap \(label) failed.") }
    }

    public func log(since: Date) -> String { "" }
}

/// What `spillover orca on` changed, so `off` can put back exactly that.
public struct OrcaSetupRecord: Codable, Equatable, Sendable {
    public var profileId: String
    public var dataDir: String
    /// The command Orca starts Claude with: Spillover's claude.
    public var shim: String
    public var onAt: Date
    /// `agentCmdOverrides.claude` before (raw JSON), nil when it was not set.
    public var previousClaude: String?
    /// Whether settings had an `agentCmdOverrides` object before.
    public var hadAgentCmdOverrides: Bool
    /// What `on` wrote there (raw JSON).
    public var writtenClaude: String
    /// `aiVaultSearch` (Orca's session search) before (raw JSON), nil when it was not set.
    public var previousSessionSearch: String?
    /// What `on` wrote there (raw JSON).
    public var writtenSessionSearch: String
    /// Claude config folders `on` added to Orca's list of folders to search.
    public var addedSearchFolders: [String]
    /// Whether that list's file existed before.
    public var hadSearchFoldersFile: Bool
    /// The backup taken before the last change.
    public var backup: String?
}

public struct OrcaSetupRecordStore {
    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    public var file: URL { env.paths.root.appendingPathComponent("orca.json") }

    public func load() -> OrcaSetupRecord? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(OrcaSetupRecord.self, from: data)
    }

    public func save(_ record: OrcaSetupRecord) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try SafeFS.ensureDir(env.paths.root)
        try SafeFS.writeAtomic(try encoder.encode(record), to: file)
    }

    public func remove() {
        try? FileManager.default.removeItem(at: file)
    }
}

/// `spillover orca on|off|status`: makes Orca start Claude through Spillover's claude (so its
/// chats use the folder's account and can be moved and resumed), and turns on Orca's session
/// search over every account Spillover knows.
///
/// Orca keeps its settings in its profile state database, which it holds open while it runs, so a
/// change stops Orca, backs the database up, changes the `settings` document (only
/// `agentCmdOverrides.claude` and `aiVaultSearch`; every other byte stays), adds the accounts'
/// Claude folders to `claude-observed-config-dirs.json`, starts Orca again and checks that it
/// serves and did not report the profile as `corrupt-document`. Anything wrong puts the backup
/// back and starts Orca again. `claudeManagedAccounts` (Orca's own Claude logins) is never read
/// for its contents or changed.
public struct OrcaSetup {
    public struct Report: Encodable, Equatable, Sendable {
        /// on, off, alreadyOn, alreadyOff, failed (status: status).
        public var outcome: String
        public var message: String
        public var installed: Bool
        /// Whether Orca runs (nil when Spillover cannot tell).
        public var running: Bool?
        /// How Orca is run, when Spillover can stop and start it.
        public var service: String?
        public var dataDir: String
        public var profile: String?
        /// activeProfileId or onlyProfile: how the profile was chosen.
        public var profileSource: String?
        /// Spillover's setup is recorded as on.
        public var on: Bool
        /// The command Orca starts Claude with (`agentCmdOverrides.claude`), when set.
        public var claudeCommand: String?
        /// Orca starts Claude through Spillover's claude.
        public var routesThroughSpillover: Bool
        /// Orca's session search (`aiVaultSearch.enabled`).
        public var sessionSearch: Bool
        /// The accounts' Claude folders in Orca's search list (their `projects` folders are
        /// searched).
        public var searchFolders: [String]
        /// Where the database was backed up before the change, when one was made.
        public var backup: String?
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case notInstalled(String)
        case runningUncontrolled
        case stillRunning
        case inUse
        case didNotServe(String)
        case corruptDocument

        public var errorDescription: String? {
            switch self {
            case .notInstalled(let why): return why
            case .runningUncontrolled:
                return "Orca is running, and Spillover cannot stop and start it on this computer. Quit Orca, run this again, then start Orca."
            case .stillRunning: return "Orca did not stop, so its settings were left alone."
            case .inUse: return "Another program still has Orca's profile state open, so it was left alone."
            case .didNotServe(let why): return "Orca did not start again after the change (\(why)), so the change was undone."
            case .corruptDocument:
                return "Orca reported its profile as corrupt-document after the change, so the change was undone."
            }
        }
    }

    private let env: SBEnvironment
    private let paths: OrcaPaths
    private let service: OrcaServiceControl?
    private let serves: () -> Bool
    private let now: () -> Date
    private let sleep: (TimeInterval) -> Void
    private let databaseInUse: (URL) -> Bool
    private let startTimeout: TimeInterval

    /// Everything that touches the computer can be replaced: tests pass a temporary data folder,
    /// a fake service, and their own clock.
    public init(
        env: SBEnvironment, paths: OrcaPaths? = nil, service: OrcaServiceControl?? = nil,
        serves: (() -> Bool)? = nil, now: @escaping () -> Date = Date.init,
        sleep: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        databaseInUse: ((URL) -> Bool)? = nil, startTimeout: TimeInterval = 90
    ) {
        self.env = env
        self.paths = paths ?? Orca(env: env).paths
        if let service {
            self.service = service
        } else {
            #if os(macOS)
            self.service = LaunchdOrcaService.detect(home: env.home)
            #else
            self.service = SystemdOrcaService.detect(processEnv: env.processEnv)
            #endif
        }
        self.serves = serves ?? { Orca(env: env).serves() }
        self.now = now
        self.sleep = sleep
        self.databaseInUse = databaseInUse ?? Self.isOpenByAnotherProcess
        self.startTimeout = startTimeout
    }

    public var shim: String { env.paths.shimsDir.appendingPathComponent("claude").path }

    /// The Claude config folders of every account Spillover knows (Default is `~/.claude`).
    public func accountFolders() -> [String] {
        let profiles = (try? ProfileStore(env: env).all()) ?? [Profile.builtInDefault()]
        var seen = Set<String>()
        return profiles.compactMap { p in
            let dir = URL(fileURLWithPath: p.configDir ?? env.paths.defaultClaudeDir.path).standardizedFileURL.path
            return seen.insert(dir).inserted ? dir : nil
        }
    }

    // MARK: status

    public func status() -> Report {
        var report = baseReport(outcome: "status")
        report.running = service?.isRunning() ?? (Orca(env: env).isFound ? serves() : nil)
        report.message = statusMessage(report)
        return report
    }

    private func statusMessage(_ r: Report) -> String {
        guard r.installed else { return "Orca was not found on this computer." }
        guard r.profile != nil else { return "Orca was found, but not which profile it uses." }
        if r.on && r.routesThroughSpillover {
            return "Orca's chats start through Spillover's claude" + (r.sessionSearch ? ", and session search covers every account." : ".")
        }
        if r.on { return "Spillover's Orca setup is recorded as on, but Orca's settings changed since: run spillover orca on again." }
        return r.routesThroughSpillover
            ? "Orca already starts Claude through Spillover's claude (set outside Spillover)."
            : "Orca starts its own claude: its chats do not follow Spillover's accounts."
    }

    private func baseReport(outcome: String) -> Report {
        let active = paths.activeProfile()
        let installed = Orca(env: env).isFound || FileManager.default.fileExists(atPath: paths.profileIndex.path) || active != nil
        var report = Report(
            outcome: outcome, message: "", installed: installed, running: nil, service: service?.name,
            dataDir: paths.dataDir.path, profile: active?.id, profileSource: active?.source,
            on: OrcaSetupRecordStore(env: env).load() != nil, claudeCommand: nil, routesThroughSpillover: false,
            sessionSearch: false, searchFolders: [], backup: nil)
        if let active, let settings = try? OrcaProfileState(database: paths.stateDatabase(active.id)).readSettings() {
            let overrides = CompactJSON.raw("agentCmdOverrides", in: settings.payload)
            report.claudeCommand = overrides.flatMap { try? JSONCDocument($0) }?.stringValue(forKey: "claude")
            report.routesThroughSpillover = report.claudeCommand == shim
            report.sessionSearch = Self.searchEnabled(CompactJSON.raw("aiVaultSearch", in: settings.payload))
        }
        let listed = Set(readSearchFolders() ?? [])
        report.searchFolders = accountFolders().filter { listed.contains($0) }
        return report
    }

    static func searchEnabled(_ raw: String?) -> Bool {
        guard let raw, let doc = try? JSONCDocument(raw) else { return false }
        return doc.rawValue(forKey: "enabled") == "true"
    }

    // MARK: on

    public func on() throws -> Report {
        guard let active = paths.activeProfile() else {
            throw Failure.notInstalled("Orca's profile state was not found under \(paths.dataDir.path).")
        }
        let state = OrcaProfileState(database: paths.stateDatabase(active.id), now: now)
        let store = OrcaSetupRecordStore(env: env)
        let existing = store.load()
        let current = try state.readSettings()
        let folders = accountFolders()
        let listed = readSearchFolders()
        let plan = try Self.planOn(payload: current.payload, shim: shim)
        let missingFolders = folders.filter { !(listed ?? []).contains($0) }
        var record = existing ?? OrcaSetupRecord(
            profileId: active.id, dataDir: paths.dataDir.path, shim: shim, onAt: now(),
            previousClaude: plan.previousClaude, hadAgentCmdOverrides: plan.hadAgentCmdOverrides,
            writtenClaude: plan.writtenClaude, previousSessionSearch: plan.previousSessionSearch,
            writtenSessionSearch: plan.writtenSessionSearch, addedSearchFolders: [],
            hadSearchFoldersFile: listed != nil, backup: nil)
        record.writtenClaude = plan.writtenClaude
        record.writtenSessionSearch = plan.writtenSessionSearch
        record.shim = shim

        if plan.payload == current.payload && missingFolders.isEmpty {
            if existing == nil { try store.save(record) }
            var report = baseReport(outcome: existing == nil ? "on" : "alreadyOn")
            report.message = existing == nil
                ? "Orca already starts Claude through Spillover's claude with session search on; nothing needed changing."
                : "Already on: Orca starts Claude through Spillover's claude."
            return report
        }

        let backup = try change(profile: active.id) {
            try state.updateSettings { payload in try Self.planOn(payload: payload, shim: shim).payload }
            if !missingFolders.isEmpty {
                try writeSearchFolders(missingFolders + (listed ?? []))
            }
            record.addedSearchFolders += missingFolders.filter { !record.addedSearchFolders.contains($0) }
            try store.save(record)
        } restoreRecord: {
            if let existing { try? store.save(existing) } else { store.remove() }
        }
        record.backup = backup.folder.path
        try? store.save(record)
        var report = baseReport(outcome: "on")
        report.backup = backup.folder.path
        report.message = "Orca's chats now start through Spillover's claude (profile \(active.id))"
            + (backup.restarted ? "; Orca was restarted." : backup.wasRunning ? "." : "; start Orca to use it.")
        return report
    }

    struct OnPlan: Equatable {
        var payload: String
        var previousClaude: String?
        var hadAgentCmdOverrides: Bool
        var writtenClaude: String
        var previousSessionSearch: String?
        var writtenSessionSearch: String
    }

    /// Pure rule (tested): the settings with `agentCmdOverrides.claude` set to `shim` and session
    /// search on. Every other byte is kept.
    static func planOn(payload: String, shim: String) throws -> OnPlan {
        var p = payload
        let writtenClaude = CompactJSON.string(shim)
        let overrides = CompactJSON.raw("agentCmdOverrides", in: p)
        var previousClaude: String?
        if let overrides {
            guard overrides.hasPrefix("{") else {
                throw OrcaProfileState.Failure.corrupt("agentCmdOverrides is not an object")
            }
            previousClaude = CompactJSON.raw("claude", in: overrides)
            if previousClaude != writtenClaude {
                p = try CompactJSON.setting(
                    "agentCmdOverrides", raw: try CompactJSON.setting("claude", raw: writtenClaude, in: overrides), in: p)
            }
        } else {
            p = try CompactJSON.setting("agentCmdOverrides", raw: "{\"claude\":\(writtenClaude)}", in: p)
        }
        let search = CompactJSON.raw("aiVaultSearch", in: p)
        var writtenSearch = "{\"enabled\":true,\"historyDays\":null}"
        if let search, search.hasPrefix("{") {
            writtenSearch = searchEnabled(search) ? search : try CompactJSON.setting("enabled", raw: "true", in: search)
        }
        if search != writtenSearch {
            p = try CompactJSON.setting("aiVaultSearch", raw: writtenSearch, in: p)
        }
        return OnPlan(
            payload: p, previousClaude: previousClaude, hadAgentCmdOverrides: overrides != nil, writtenClaude: writtenClaude,
            previousSessionSearch: search, writtenSessionSearch: writtenSearch)
    }

    // MARK: off

    public func off() throws -> Report {
        let store = OrcaSetupRecordStore(env: env)
        guard let record = store.load() else {
            var report = baseReport(outcome: "alreadyOff")
            report.message = "Spillover's Orca setup is not on; nothing to undo."
            return report
        }
        let database = paths.stateDatabase(record.profileId)
        let state = OrcaProfileState(database: database, now: now)
        guard FileManager.default.fileExists(atPath: database.path) else {
            throw Failure.notInstalled("Orca's profile \(record.profileId) was not found under \(paths.dataDir.path).")
        }
        let current = try state.readSettings()
        let restored = try Self.planOff(payload: current.payload, record: record)
        let listed = readSearchFolders()
        let keptFolders = listed.map { list in list.filter { !record.addedSearchFolders.contains($0) } }
        let foldersChange = listed != nil && keptFolders != listed

        if restored == current.payload && !foldersChange {
            store.remove()
            var report = baseReport(outcome: "off")
            report.message = "Spillover's Orca setup is off; Orca's settings had nothing of it left to undo."
            return report
        }
        let backup = try change(profile: record.profileId) {
            try state.updateSettings { payload in try Self.planOff(payload: payload, record: record) }
            if foldersChange, let keptFolders {
                if keptFolders.isEmpty && !record.hadSearchFoldersFile {
                    try? FileManager.default.removeItem(at: paths.observedClaudeConfigDirs)
                } else {
                    try writeSearchFolders(keptFolders)
                }
            }
            store.remove()
        } restoreRecord: {
            try? store.save(record)
        }
        var report = baseReport(outcome: "off")
        report.backup = backup.folder.path
        report.message = "Orca starts its own claude again, as before"
            + (backup.restarted ? "; Orca was restarted." : backup.wasRunning ? "." : "; start Orca to use it.")
        return report
    }

    /// Pure rule (tested): the settings with what `on` wrote put back as it was, where it is still
    /// what `on` wrote (a value changed since is left alone).
    static func planOff(payload: String, record: OrcaSetupRecord) throws -> String {
        var p = payload
        if let overrides = CompactJSON.raw("agentCmdOverrides", in: p), overrides.hasPrefix("{"),
            CompactJSON.raw("claude", in: overrides) == record.writtenClaude
        {
            var restored: String
            if let previous = record.previousClaude {
                restored = try CompactJSON.setting("claude", raw: previous, in: overrides)
            } else {
                restored = try CompactJSON.removing("claude", from: overrides)
            }
            if !record.hadAgentCmdOverrides && restored.trimmingCharacters(in: .whitespaces) == "{}" {
                p = try CompactJSON.removing("agentCmdOverrides", from: p)
            } else {
                p = try CompactJSON.setting("agentCmdOverrides", raw: restored, in: p)
            }
        }
        if let search = CompactJSON.raw("aiVaultSearch", in: p), search == record.writtenSessionSearch,
            record.previousSessionSearch != record.writtenSessionSearch
        {
            if let previous = record.previousSessionSearch {
                p = try CompactJSON.setting("aiVaultSearch", raw: previous, in: p)
            } else {
                p = try CompactJSON.removing("aiVaultSearch", from: p)
            }
        }
        return p
    }

    // MARK: The safe change

    struct Backup {
        let folder: URL
        let wasRunning: Bool
        let restarted: Bool
    }

    /// Stops Orca, backs up its profile state and search list, runs `body`, starts Orca again and
    /// checks it. When anything fails after the backup, the backup is put back, `restoreRecord`
    /// runs, and Orca is started again as it was.
    private func change(profile: String, _ body: () throws -> Void, restoreRecord: () -> Void) throws -> Backup {
        let wasRunning: Bool
        if let service {
            wasRunning = service.isRunning()
            if wasRunning {
                try service.stop()
                var waited: TimeInterval = 0
                while service.isRunning() && waited < 30 { sleep(1); waited += 1 }
                guard !service.isRunning() else { throw Failure.stillRunning }
            }
        } else {
            if Orca(env: env).isFound && serves() { throw Failure.runningUncontrolled }
            wasRunning = false
        }
        let database = paths.stateDatabase(profile)
        guard !databaseInUse(database) else {
            if wasRunning { try? service?.start() }
            throw Failure.inUse
        }
        let folder: URL
        do {
            folder = try backUp(database)
        } catch {
            if wasRunning { try? service?.start() }
            throw error
        }
        do {
            try body()
        } catch {
            restore(folder, database: database)
            restoreRecord()
            if wasRunning { try? service?.start() }
            throw error
        }
        guard wasRunning, let service else { return Backup(folder: folder, wasRunning: wasRunning, restarted: false) }
        do {
            try startAndCheck(service)
        } catch {
            try? service.stop()
            var waited: TimeInterval = 0
            while service.isRunning() && waited < 30 { sleep(1); waited += 1 }
            restore(folder, database: database)
            restoreRecord()
            try? service.start()
            throw error
        }
        return Backup(folder: folder, wasRunning: true, restarted: true)
    }

    /// Starts Orca and waits until it serves, failing as soon as its log reports the profile as
    /// corrupt-document.
    private func startAndCheck(_ service: OrcaServiceControl) throws {
        let startedAt = now().addingTimeInterval(-1)
        let logMark = (try? FileManager.default.attributesOfItem(atPath: paths.daemonLog.path)[.size] as? NSNumber)?.uint64Value ?? 0
        try service.start()
        var waited: TimeInterval = 0
        while true {
            if Self.reportsCorruption(service.log(since: startedAt) + logTail(after: logMark)) { throw Failure.corruptDocument }
            if serves() {
                // One more look: a profile Orca refuses is reported as it loads.
                sleep(2)
                if Self.reportsCorruption(service.log(since: startedAt) + logTail(after: logMark)) { throw Failure.corruptDocument }
                return
            }
            guard waited < startTimeout else {
                throw Failure.didNotServe(service.isRunning() ? "it did not answer" : "it is not running")
            }
            sleep(2)
            waited += 2
        }
    }

    /// Pure rule (tested): a log that reports Orca refusing a profile document.
    static func reportsCorruption(_ log: String) -> Bool {
        ["corrupt-document", "ProfileStateDocumentCorruptionError", "Profile state document hash mismatch"]
            .contains { log.contains($0) }
    }

    private func logTail(after offset: UInt64) -> String {
        guard let handle = try? FileHandle(forReadingFrom: paths.daemonLog) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        guard size > offset else { return "" }
        try? handle.seek(toOffset: max(offset, size > 4_000_000 ? size - 4_000_000 : 0))
        return String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
    }

    static let databaseSuffixes = ["", "-wal", "-shm"]

    private func backUp(_ database: URL) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = env.paths.backupsDir.appendingPathComponent("orca", isDirectory: true)
        var folder = base.appendingPathComponent(formatter.string(from: now()), isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = base.appendingPathComponent("\(formatter.string(from: now()))-\(n)", isDirectory: true)
            n += 1
        }
        try SafeFS.ensureDir(folder)
        let fm = FileManager.default
        for suffix in Self.databaseSuffixes {
            let source = URL(fileURLWithPath: database.path + suffix)
            if fm.fileExists(atPath: source.path) {
                try fm.copyItem(at: source, to: folder.appendingPathComponent(source.lastPathComponent))
            }
        }
        if fm.fileExists(atPath: paths.observedClaudeConfigDirs.path) {
            try fm.copyItem(at: paths.observedClaudeConfigDirs, to: folder.appendingPathComponent(paths.observedClaudeConfigDirs.lastPathComponent))
        }
        return folder
    }

    private func restore(_ folder: URL, database: URL) {
        let fm = FileManager.default
        for suffix in Self.databaseSuffixes {
            let target = URL(fileURLWithPath: database.path + suffix)
            let saved = folder.appendingPathComponent(target.lastPathComponent)
            try? fm.removeItem(at: target)
            if fm.fileExists(atPath: saved.path) { try? fm.copyItem(at: saved, to: target) }
        }
        let list = paths.observedClaudeConfigDirs
        let savedList = folder.appendingPathComponent(list.lastPathComponent)
        try? fm.removeItem(at: list)
        if fm.fileExists(atPath: savedList.path) { try? fm.copyItem(at: savedList, to: list) }
    }

    // MARK: Orca's search list

    /// The folders in `claude-observed-config-dirs.json`, nil when the file is missing or is not
    /// a list of strings (then it is never changed).
    func readSearchFolders() -> [String]? {
        guard let data = try? Data(contentsOf: paths.observedClaudeConfigDirs),
            let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any]
        else { return nil }
        let strings = list.compactMap { $0 as? String }
        return strings.count == list.count ? strings : nil
    }

    /// Writes the list as Orca does (`JSON.stringify`, owner-only).
    private func writeSearchFolders(_ folders: [String]) throws {
        if FileManager.default.fileExists(atPath: paths.observedClaudeConfigDirs.path), readSearchFolders() == nil {
            return  // Not a list Spillover understands: left alone.
        }
        var seen = Set<String>()
        let unique = folders.filter { seen.insert($0).inserted }
        let text = "[" + unique.map(CompactJSON.string).joined(separator: ",") + "]"
        try SafeFS.writeAtomic(Data(text.utf8), to: paths.observedClaudeConfigDirs, mode: 0o600)
    }

    // MARK: Is the database open?

    /// Linux: whether any process of this user has the database (or its WAL) open, from /proc.
    /// Elsewhere this cannot be told cheaply, and stopping Orca is relied on.
    static func isOpenByAnotherProcess(_ database: URL) -> Bool {
        #if os(Linux)
        let targets = Set(databaseSuffixes.map { database.resolvingSymlinksInPath().path + $0 })
        let me = getpid()
        let fm = FileManager.default
        for entry in (try? fm.contentsOfDirectory(atPath: "/proc")) ?? [] {
            guard let pid = Int32(entry), pid != me else { continue }
            let fdDir = "/proc/\(entry)/fd"
            for fd in (try? fm.contentsOfDirectory(atPath: fdDir)) ?? [] {
                if let target = try? fm.destinationOfSymbolicLink(atPath: "\(fdDir)/\(fd)"), targets.contains(target) { return true }
            }
        }
        return false
        #else
        return false
        #endif
    }
}
