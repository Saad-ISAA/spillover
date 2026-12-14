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
    /// Whether `log(since:)` reads a real log (false: it always answers empty).
    var hasLog: Bool { get }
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
    public var hasLog: Bool { Self.tool("journalctl") != nil }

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

/// Orca's server run by launchd from a launch agent whose program is Orca's own (macOS).
public struct LaunchdOrcaService: OrcaServiceControl {
    public let label: String
    public let plist: URL
    private let runner: CommandRunning

    public init(label: String, plist: URL, runner: CommandRunning = SystemCommandRunner()) {
        self.label = label
        self.plist = plist
        self.runner = runner
    }

    /// The launch agent in `~/Library/LaunchAgents` whose program (`Program`, or the first of
    /// `ProgramArguments`) is Orca's: never one picked by its file name alone (an
    /// `com.orcaslicer.*` agent is not Orca's).
    public static func detect(home: URL, runner: CommandRunning = SystemCommandRunner()) -> LaunchdOrcaService? {
        let dir = home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        for file in names where file.hasSuffix(".plist") {
            let url = dir.appendingPathComponent(file)
            guard let data = try? Data(contentsOf: url),
                let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                let label = plist["Label"] as? String, !label.isEmpty,
                isOrcaProgram(plist)
            else { continue }
            return LaunchdOrcaService(label: label, plist: url, runner: runner)
        }
        return nil
    }

    /// Pure rule (tested): a launch agent whose program is Orca's server or app.
    static func isOrcaProgram(_ plist: [String: Any]) -> Bool {
        let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first
        guard let program else { return false }
        let name = (program as NSString).lastPathComponent
        return Orca.isOrcaProcess(ProcessAncestor(name: name, path: program))
            && (name == "orca-ide" || name == "orcad" || name == "Orca" || program.contains("/Orca.app/Contents/MacOS/"))
    }

    public var name: String? { "the launch agent \(label)" }
    public var hasLog: Bool { false }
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
/// back and starts Orca again; when that cannot be done safely the error says so and names the
/// backup. `claudeManagedAccounts` (Orca's own Claude logins) is never read for its contents or
/// changed.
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
        /// Spillover's claude was set in Orca by hand, not by `spillover orca on` (off leaves it).
        public var claudeSetByHand: Bool = false
        /// Orca's session search (`aiVaultSearch.enabled`).
        public var sessionSearch: Bool
        /// The accounts' Claude folders in Orca's search list (their `projects` folders are
        /// searched).
        public var searchFolders: [String]
        /// Where the database was backed up before the change, when one was made.
        public var backup: String?
        /// After a restart: passed (Orca's log showed no corrupt-document) or unavailable (its log
        /// could not be read, so only "it serves" was checked). nil when Orca was not restarted.
        public var corruptionCheck: String? = nil
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case notInstalled(String)
        case runningUncontrolled
        case stillRunning
        /// An Orca outside the service Spillover stopped still runs.
        case otherOrcaRuns
        case inUse
        /// Orca agents are working (how many); `--force` restarts Orca anyway.
        case busy(Int)
        /// Orca's agents could not be listed (why), so whether any works is not known.
        case busyUnknown(String)
        /// Another `spillover orca on` or `off` is running.
        case locked
        case didNotServe(String)
        case corruptDocument
        /// Setup was turned on for another Orca profile than the one Orca uses now.
        case otherProfile(recorded: String, active: String)
        case badRecord(String)
        /// The change went wrong and could not be undone (why); Orca's files from before are in
        /// the backup folder.
        case notUndone(String, backup: String)

        /// The exit code of `spillover orca on|off` for this failure: 3 when Orca agents are (or
        /// may be) working or waiting (`--force` would go ahead), 4 for the other refusals that
        /// left everything as it was (Orca's database in use, another Orca running, Orca running
        /// where Spillover cannot restart it or not stopping, another on or off running), 1 for
        /// the rest.
        public var exitCode: Int32 {
            switch self {
            case .busy, .busyUnknown: return OrcaSetup.exitBusy
            case .inUse, .otherOrcaRuns, .runningUncontrolled, .stillRunning, .locked: return OrcaSetup.exitRefused
            default: return 1
            }
        }

        /// Refused only because Orca agents are (or may be) working: `--force` would go ahead.
        public var needsForce: Bool {
            switch self {
            case .busy, .busyUnknown: return true
            default: return false
            }
        }

        public var errorDescription: String? {
            switch self {
            case .notInstalled(let why): return why
            case .runningUncontrolled:
                return "Orca is running, and Spillover cannot stop and start it on this computer. Quit Orca, run this again, then start Orca."
            case .stillRunning: return "Orca did not stop, so its settings were left alone."
            case .otherOrcaRuns:
                return "Another Orca is running outside the service Spillover stopped, so its settings were left alone. Quit it and run this again."
            case .inUse: return "Another program still has Orca's profile state open (or Spillover could not check), so it was left alone."
            case .busy(let n):
                return "\(n == 1 ? "An Orca agent is" : "\(n) Orca agents are") working or waiting for an answer, so Orca was not restarted. Run this again when \(n == 1 ? "it is done" : "they are done"), or with --force to restart Orca now."
            case .busyUnknown(let why):
                return "Spillover could not see whether Orca's agents are working (\(why)), so Orca was not restarted. Run this again with --force to restart Orca anyway."
            case .locked: return "Another spillover orca on or off is running. Wait for it to finish, then run this again."
            case .didNotServe(let why): return "Orca did not start again after the change (\(why)), so the change was undone."
            case .corruptDocument:
                return "Orca reported its profile as corrupt-document after the change, so the change was undone."
            case .otherProfile(let recorded, let active):
                return "Spillover's Orca setup was made for Orca profile \(recorded), but Orca now uses \(active). Switch Orca back to \(recorded) and run spillover orca off there first; the other profile was left alone."
            case .badRecord(let why): return "Spillover's Orca record (orca.json) is not usable: \(why). Nothing was changed."
            case .notUndone(let why, let backup):
                return "The change could not be undone: \(why). Orca's files from before the change are in \(backup); put them back by hand while Orca is stopped."
            }
        }
    }

    /// Exit codes of `spillover orca on|off` (see `Failure.exitCode`).
    public static let exitBusy: Int32 = 3
    public static let exitRefused: Int32 = 4

    /// What `spillover orca on|off` prints and exits with. A refusal (`exitCode` 3 or 4) is a
    /// report too (outcome `busy` or `refused`, with the reason as its message), so `--json`
    /// always prints a report; any other failure is thrown.
    public func commandResult(_ run: () throws -> Report) throws -> (report: Report, exitCode: Int32) {
        do {
            return (try run(), 0)
        } catch let failure as Failure where failure.exitCode != 1 {
            var report = status()
            report.outcome = failure.needsForce ? "busy" : "refused"
            report.message = failure.localizedDescription
            return (report, failure.exitCode)
        }
    }

    private let env: SBEnvironment
    private let paths: OrcaPaths
    private let service: OrcaServiceControl?
    private let serves: () -> Bool
    private let processes: OrcaProcesses
    private let agents: () throws -> [Orca.Agent]
    private let now: () -> Date
    private let sleep: (TimeInterval) -> Void
    private let startTimeout: TimeInterval
    private let copyFile: (URL, URL) throws -> Void

    /// Everything that touches the computer can be replaced: tests pass a temporary data folder,
    /// a fake service, a fake process list and lsof, their own clock, and a file copy that can
    /// fail. `agents` lists Orca's agents (`orca-ide agent list`), to see which are working.
    public init(
        env: SBEnvironment, paths: OrcaPaths? = nil, service: OrcaServiceControl?? = nil,
        serves: (() -> Bool)? = nil, processes: OrcaProcesses = .system(),
        agents: (() throws -> [Orca.Agent])? = nil,
        now: @escaping () -> Date = Date.init,
        sleep: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        startTimeout: TimeInterval = 90,
        copyFile: @escaping (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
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
        let serves = serves ?? { Orca(env: env).serves() }
        self.serves = serves
        self.processes = processes
        self.agents = agents ?? { try Orca(env: env).agents() }
        self.now = now
        self.sleep = sleep
        self.startTimeout = startTimeout
        self.copyFile = copyFile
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
        var report = baseReport(outcome: "status", paths: paths)
        report.running = service?.isRunning() ?? (Orca(env: env).isFound ? serves() : nil)
        report.message = statusMessage(report)
        return report
    }

    private func statusMessage(_ r: Report) -> String {
        guard r.installed else { return "Orca was not found on this computer." }
        guard r.profile != nil else { return "Orca was found, but not which profile it uses." }
        if r.on && r.routesThroughSpillover {
            let how = r.claudeSetByHand ? " (set by hand before Spillover's setup; turning this off leaves it)" : ""
            return "Orca's chats start through Spillover's claude\(how)" + (r.sessionSearch ? ", and session search covers every account." : ".")
        }
        if r.on { return "Spillover's Orca setup is recorded as on, but Orca's settings changed since: run spillover orca on again." }
        return r.routesThroughSpillover
            ? "Orca already starts Claude through Spillover's claude (set by hand)."
            : "Orca starts its own claude: its chats do not follow Spillover's accounts."
    }

    private func baseReport(outcome: String, paths: OrcaPaths) -> Report {
        let active = paths.activeProfile()
        let record = OrcaSetupRecordStore(env: env).load()
        let installed = Orca(env: env).isFound || FileManager.default.fileExists(atPath: paths.profileIndex.path) || active != nil
        var report = Report(
            outcome: outcome, message: "", installed: installed, running: nil, service: service?.name,
            dataDir: paths.dataDir.path, profile: active?.id, profileSource: active?.source,
            on: record != nil, claudeCommand: nil, routesThroughSpillover: false,
            sessionSearch: false, searchFolders: [], backup: nil)
        if let active, let settings = try? OrcaProfileState(database: paths.stateDatabase(active.id)).readSettings() {
            let overrides = CompactJSON.raw("agentCmdOverrides", in: settings.payload)
            report.claudeCommand = overrides.flatMap { try? JSONCDocument($0) }?.stringValue(forKey: "claude")
            report.routesThroughSpillover = report.claudeCommand == shim
            report.sessionSearch = Self.searchEnabled(CompactJSON.raw("aiVaultSearch", in: settings.payload))
        }
        if report.routesThroughSpillover {
            report.claudeSetByHand = record.map { $0.previousClaude == $0.writtenClaude } ?? true
        }
        let listed = Set(readSearchFolders(paths) ?? [])
        report.searchFolders = accountFolders().filter { listed.contains($0) }
        return report
    }

    static func searchEnabled(_ raw: String?) -> Bool {
        guard let raw, let doc = try? JSONCDocument(raw) else { return false }
        return doc.rawValue(forKey: "enabled") == "true"
    }

    // MARK: on

    /// Turns the setup on. Refused while Orca agents are working, unless `force`. Only one
    /// `on` or `off` runs at a time (a lock in Spillover's folder; a second fails at once).
    public func on(force: Bool = false) throws -> Report {
        try SafeFS.withLockOrFail(lockFile, busy: Failure.locked) { try onLocked(force: force) }
    }

    /// The lock `on` and `off` hold, so the app and the CLI never restore over each other.
    public var lockFile: URL { env.paths.root.appendingPathComponent("orca.lock") }

    private func onLocked(force: Bool) throws -> Report {
        guard let active = paths.activeProfile() else {
            throw Failure.notInstalled("Orca's profile state was not found under \(paths.dataDir.path).")
        }
        let store = OrcaSetupRecordStore(env: env)
        let existing = store.load()
        if let existing, existing.profileId != active.id {
            throw Failure.otherProfile(recorded: existing.profileId, active: active.id)
        }
        let state = OrcaProfileState(database: paths.stateDatabase(active.id), now: now)
        let current = try state.readSettings()
        let folders = accountFolders()
        let plan = try Self.planOn(payload: current.payload, shim: shim)
        let missingNow = folders.filter { !(readSearchFolders(paths) ?? []).contains($0) }
        let fresh = OrcaSetupRecord(
            profileId: active.id, dataDir: paths.dataDir.path, shim: shim, onAt: now(),
            previousClaude: nil, hadAgentCmdOverrides: false, writtenClaude: "", previousSessionSearch: nil,
            writtenSessionSearch: "", addedSearchFolders: [],
            hadSearchFoldersFile: FileManager.default.fileExists(atPath: paths.observedClaudeConfigDirs.path), backup: nil)
        var record = Self.recordAfterOn(existing ?? fresh, isNew: existing == nil, plan: plan, shim: shim)

        if plan.payload == current.payload && missingNow.isEmpty {
            if existing == nil { try store.save(record) }
            var report = baseReport(outcome: existing == nil ? "on" : "alreadyOn", paths: paths)
            report.message = existing == nil
                ? "Orca already starts Claude through Spillover's claude with session search on; nothing needed changing."
                : "Already on: Orca starts Claude through Spillover's claude."
            return report
        }

        let isNew = existing == nil
        let outcome = try change(profile: active.id, paths: paths, force: force) {
            // Plan again from the settings as they are now Orca is stopped.
            try state.updateSettings { payload in
                let plan = try Self.planOn(payload: payload, shim: shim)
                record = Self.recordAfterOn(existing ?? fresh, isNew: existing == nil, plan: plan, shim: shim)
                return plan.payload
            }
            // Read again now that Orca is stopped, so folders it added just before are kept.
            let listed = readSearchFolders(paths)
            if isNew { record.hadSearchFoldersFile = FileManager.default.fileExists(atPath: paths.observedClaudeConfigDirs.path) }
            let missing = folders.filter { !(listed ?? []).contains($0) }
            if !missing.isEmpty, try writeSearchFolders(missing + (listed ?? []), paths: paths) {
                record.addedSearchFolders += missing.filter { !record.addedSearchFolders.contains($0) }
            }
            try store.save(record)
        } restoreRecord: {
            if let existing { try? store.save(existing) } else { store.remove() }
        }
        record.backup = outcome.folder.path
        try? store.save(record)
        var report = baseReport(outcome: "on", paths: paths)
        report.backup = outcome.folder.path
        report.corruptionCheck = outcome.corruptionCheck
        report.message = "Orca's chats now start through Spillover's claude (profile \(active.id))"
            + Self.restartWords(outcome)
        return report
    }

    /// Pure rule (tested): the record after `on` writes `plan`. A first `on` remembers the values
    /// it replaces. A repeat `on` keeps the values from before the first, except where the
    /// current value is not what Spillover last wrote: the person changed it since, so that value
    /// becomes the one `off` puts back.
    static func recordAfterOn(_ base: OrcaSetupRecord, isNew: Bool, plan: OnPlan, shim: String) -> OrcaSetupRecord {
        var r = base
        if isNew || plan.previousClaude != base.writtenClaude {
            r.previousClaude = plan.previousClaude
            r.hadAgentCmdOverrides = plan.hadAgentCmdOverrides
        }
        if isNew || plan.previousSessionSearch != base.writtenSessionSearch {
            r.previousSessionSearch = plan.previousSessionSearch
        }
        r.writtenClaude = plan.writtenClaude
        r.writtenSessionSearch = plan.writtenSessionSearch
        r.shim = shim
        return r
    }

    static func restartWords(_ outcome: Backup) -> String {
        if outcome.restarted {
            return outcome.corruptionCheck == "unavailable"
                ? "; Orca was restarted and serves. Its log could not be read, so it was not checked for corrupt-document."
                : "; Orca was restarted."
        }
        return outcome.wasRunning ? "." : "; start Orca to use it."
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

    /// Turns the setup off. Refused while Orca agents are working, unless `force`.
    public func off(force: Bool = false) throws -> Report {
        try SafeFS.withLockOrFail(lockFile, busy: Failure.locked) { try offLocked(force: force) }
    }

    private func offLocked(force: Bool) throws -> Report {
        let store = OrcaSetupRecordStore(env: env)
        guard let record = store.load() else {
            var report = baseReport(outcome: "alreadyOff", paths: paths)
            report.message = "Spillover's Orca setup is not on; nothing to undo."
            return report
        }
        guard OrcaPaths.isProfileId(record.profileId) else { throw Failure.badRecord("its profile id is not a profile name") }
        guard record.dataDir.hasPrefix("/") else { throw Failure.badRecord("its Orca folder is not an absolute path") }
        // The Orca folder `on` changed, which is where its changes are undone.
        let paths = OrcaPaths(dataDir: URL(fileURLWithPath: record.dataDir, isDirectory: true))
        if let active = paths.activeProfile(), active.id != record.profileId {
            throw Failure.otherProfile(recorded: record.profileId, active: active.id)
        }
        let database = paths.stateDatabase(record.profileId)
        let state = OrcaProfileState(database: database, now: now)
        guard FileManager.default.fileExists(atPath: database.path) else {
            throw Failure.notInstalled("Orca's profile \(record.profileId) was not found under \(paths.dataDir.path).")
        }
        let current = try state.readSettings()
        let restored = try Self.planOff(payload: current.payload, record: record)
        let listedBefore = readSearchFolders(paths)
        let foldersChangeBefore = Self.keptFolders(listedBefore, record: record) != listedBefore

        if restored == current.payload && !foldersChangeBefore {
            store.remove()
            var report = baseReport(outcome: "off", paths: paths)
            report.message = "Spillover's Orca setup is off; Orca's settings had nothing of it left to undo."
            return report
        }
        let outcome = try change(profile: record.profileId, paths: paths, force: force) {
            try state.updateSettings { payload in try Self.planOff(payload: payload, record: record) }
            // Read again now that Orca is stopped: only folders `on` added are taken out.
            let listed = readSearchFolders(paths)
            if let listed, let kept = Self.keptFolders(listed, record: record), kept != listed {
                if kept.isEmpty && !record.hadSearchFoldersFile {
                    try FileManager.default.removeItem(at: paths.observedClaudeConfigDirs)
                } else {
                    _ = try writeSearchFolders(kept, paths: paths)
                }
            }
            store.remove()
        } restoreRecord: {
            try? store.save(record)
        }
        var report = baseReport(outcome: "off", paths: paths)
        report.backup = outcome.folder.path
        report.corruptionCheck = outcome.corruptionCheck
        report.message = "Orca starts its own claude again, as before" + Self.restartWords(outcome)
        return report
    }

    /// Pure rule (tested): the list without the folders `on` added (nil stays nil).
    static func keptFolders(_ listed: [String]?, record: OrcaSetupRecord) -> [String]? {
        listed.map { list in list.filter { !record.addedSearchFolders.contains($0) } }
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
        /// passed or unavailable after a restart, else nil.
        var corruptionCheck: String? = nil
    }

    /// Stops Orca, backs up its profile state and search list, runs `body`, starts Orca again and
    /// checks it. When anything fails after the backup, the backup is put back (only once Orca is
    /// surely stopped), `restoreRecord` runs, and Orca is started again as it was. When the backup
    /// cannot be put back safely, `notUndone` names the backup folder.
    private func change(
        profile: String, paths: OrcaPaths, force: Bool, _ body: () throws -> Void, restoreRecord: () -> Void
    ) throws -> Backup {
        let wasRunning: Bool
        if let service {
            wasRunning = service.isRunning()
            if wasRunning {
                if !force { try refuseWhileAgentsWork() }
                try service.stop()
                guard waitUntilStopped(service) else { throw Failure.stillRunning }
            }
            // An Orca the service does not run (the app opened by hand) would hold the database.
            // Right after a stop, Orca's process may still be exiting: give it a few seconds.
            if wasRunning ? orcaStillRunsAfterStop() : processes.orcaRuns() {
                if wasRunning { try? service.start() }
                throw Failure.otherOrcaRuns
            }
        } else {
            // Nothing Spillover can stop: never edit a database a running Orca holds.
            if serves() || processes.orcaRuns() { throw Failure.runningUncontrolled }
            wasRunning = false
        }
        let database = paths.stateDatabase(profile)
        guard !processes.databaseInUse(database) else {
            if wasRunning { try? service?.start() }
            throw Failure.inUse
        }
        let folder: URL
        do {
            folder = try backUp(database, paths: paths)
        } catch {
            if wasRunning { try? service?.start() }
            throw error
        }
        do {
            try body()
        } catch {
            try undo(folder, database: database, paths: paths, after: error, restoreRecord: restoreRecord)
            if wasRunning { try? service?.start() }
            throw error
        }
        guard wasRunning, let service else { return Backup(folder: folder, wasRunning: wasRunning, restarted: false) }
        let check: String
        do {
            check = try startAndCheck(service, paths: paths)
        } catch {
            try? service.stop()
            guard waitUntilStopped(service) else {
                // Orca came back (or never went): putting files back under it would corrupt them.
                throw Failure.notUndone(
                    "\(error.localizedDescription) Orca is still running, so its files were not put back", backup: folder.path)
            }
            try undo(folder, database: database, paths: paths, after: error, restoreRecord: restoreRecord)
            try? service.start()
            throw error
        }
        return Backup(folder: folder, wasRunning: true, restarted: true, corruptionCheck: check)
    }

    /// Refuses while any Orca agent but the caller's own chat is working. When Orca's agents
    /// cannot be listed (Orca's command is there but fails), that is refused too.
    private func refuseWhileAgentsWork() throws {
        let list: [Orca.Agent]
        do {
            list = try agents()
        } catch Orca.Failure.notFound {
            return
        } catch {
            throw Failure.busyUnknown(error.localizedDescription)
        }
        let own = (env.processEnv["ORCA_AGENT_SESSION_ID"]).flatMap(Orca.bareSessionId)
        let working = list.filter { Self.holdsRestart($0) && ($0.sessionId == nil || $0.sessionId != own) }
        if !working.isEmpty { throw Failure.busy(working.count) }
    }

    /// Pure rule (tested): an agent that is working, or waiting for a person (a question or a
    /// permission prompt: `blocked` or `waiting`), holds a restart back.
    static func holdsRestart(_ agent: Orca.Agent) -> Bool {
        agent.state == "working" || agent.needsAPerson
    }

    /// How long, and how often, Orca is looked for after a stop before it counts as still running.
    static let exitWait: TimeInterval = 5
    static let exitPoll: TimeInterval = 0.25

    /// Whether Orca's server or app still runs after the stop: looked for every `exitPoll` for up
    /// to `exitWait` (a process still exiting is not another Orca).
    private func orcaStillRunsAfterStop() -> Bool {
        var waited: TimeInterval = 0
        while processes.orcaRuns() {
            guard waited < Self.exitWait else { return true }
            sleep(Self.exitPoll)
            waited += Self.exitPoll
        }
        return false
    }

    private func waitUntilStopped(_ service: OrcaServiceControl) -> Bool {
        var waited: TimeInterval = 0
        while service.isRunning() && waited < 30 { sleep(1); waited += 1 }
        return !service.isRunning()
    }

    /// Puts the backup back after `error`; when that fails, throws `notUndone` instead of `error`.
    private func undo(
        _ folder: URL, database: URL, paths: OrcaPaths, after error: Error, restoreRecord: () -> Void
    ) throws {
        do {
            try restore(folder, database: database, paths: paths)
        } catch let why {
            throw Failure.notUndone("\(error.localizedDescription) Then putting the backup back failed: \(why.localizedDescription)", backup: folder.path)
        }
        restoreRecord()
    }

    /// Starts Orca and waits until it serves, failing as soon as its log reports the profile as
    /// corrupt-document. Returns passed, or unavailable when no log could be read.
    private func startAndCheck(_ service: OrcaServiceControl, paths: OrcaPaths) throws -> String {
        let startedAt = now().addingTimeInterval(-1)
        let daemonLogExists = FileManager.default.fileExists(atPath: paths.daemonLog.path)
        let logMark = (try? FileManager.default.attributesOfItem(atPath: paths.daemonLog.path)[.size] as? NSNumber)?.uint64Value ?? 0
        try service.start()
        let readable = service.hasLog || daemonLogExists
        var waited: TimeInterval = 0
        while true {
            if Self.reportsCorruption(service.log(since: startedAt) + Self.logTail(after: logMark, file: paths.daemonLog)) { throw Failure.corruptDocument }
            if serves() {
                // One more look: a profile Orca refuses is reported as it loads.
                sleep(2)
                if Self.reportsCorruption(service.log(since: startedAt) + Self.logTail(after: logMark, file: paths.daemonLog)) { throw Failure.corruptDocument }
                return readable ? "passed" : "unavailable"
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

    /// What Orca's daemon log gained after `offset`. A log now smaller than that was rotated or
    /// truncated since, so all of it is new.
    static func logTail(after offset: UInt64, file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let from = size < offset ? 0 : offset
        guard size > from else { return "" }
        try? handle.seek(toOffset: max(from, size > 4_000_000 ? size - 4_000_000 : 0))
        return String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
    }

    static let databaseSuffixes = ["", "-wal", "-shm"]

    private func backUp(_ database: URL, paths: OrcaPaths) throws -> URL {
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
                try copyFile(source, folder.appendingPathComponent(source.lastPathComponent))
            }
        }
        if fm.fileExists(atPath: paths.observedClaudeConfigDirs.path) {
            try copyFile(paths.observedClaudeConfigDirs, folder.appendingPathComponent(paths.observedClaudeConfigDirs.lastPathComponent))
        }
        return folder
    }

    static let restoreSuffix = ".spillover-restore"

    /// Puts the backup back: every backed-up file is first copied beside its target under a
    /// temporary name (a failed copy leaves the current files as they are), then renamed into
    /// place, and a file the backup did not have (a -wal or -shm made since, or a search list) is
    /// removed. Throws on the first failure.
    func restore(_ folder: URL, database: URL, paths: OrcaPaths) throws {
        let fm = FileManager.default
        var targets = Self.databaseSuffixes.map { URL(fileURLWithPath: database.path + $0) }
        targets.append(paths.observedClaudeConfigDirs)
        var staged: [(temp: URL, target: URL)] = []
        var absent: [URL] = []
        do {
            for target in targets {
                let saved = folder.appendingPathComponent(target.lastPathComponent)
                if fm.fileExists(atPath: saved.path) {
                    let temp = URL(fileURLWithPath: target.path + Self.restoreSuffix)
                    try? fm.removeItem(at: temp)
                    try copyFile(saved, temp)
                    staged.append((temp, target))
                } else {
                    absent.append(target)
                }
            }
        } catch {
            for s in staged { try? fm.removeItem(at: s.temp) }
            throw error
        }
        // The database itself first, then its -wal and -shm, then the list.
        for s in staged {
            guard rename(s.temp.path, s.target.path) == 0 else {
                let why = String(cString: strerror(errno))
                for rest in staged { try? fm.removeItem(at: rest.temp) }
                throw OrcaServiceError("could not put \(s.target.lastPathComponent) back: \(why)")
            }
        }
        for target in absent where fm.fileExists(atPath: target.path) {
            try fm.removeItem(at: target)
        }
    }

    // MARK: Orca's search list

    /// The folders in `claude-observed-config-dirs.json`, nil when the file is missing or is not
    /// a list of strings (then it is never changed).
    func readSearchFolders(_ paths: OrcaPaths) -> [String]? {
        guard let data = try? Data(contentsOf: paths.observedClaudeConfigDirs),
            let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any]
        else { return nil }
        let strings = list.compactMap { $0 as? String }
        return strings.count == list.count ? strings : nil
    }

    /// Writes the list as Orca does (`JSON.stringify`, owner-only). Returns false when the file
    /// holds something Spillover does not understand (then it is left alone).
    private func writeSearchFolders(_ folders: [String], paths: OrcaPaths) throws -> Bool {
        if FileManager.default.fileExists(atPath: paths.observedClaudeConfigDirs.path), readSearchFolders(paths) == nil {
            return false
        }
        var seen = Set<String>()
        let unique = folders.filter { seen.insert($0).inserted }
        let text = "[" + unique.map(CompactJSON.string).joined(separator: ",") + "]"
        try SafeFS.writeAtomic(Data(text.utf8), to: paths.observedClaudeConfigDirs, mode: 0o600)
        return true
    }

    // MARK: Is Orca running?

    /// Linux: whether any process of this user has the database (or its WAL) open, from /proc.
    /// Elsewhere `OrcaProcesses` asks lsof.
    static func isOpenByAnotherProcess(_ database: URL, ownPid: Int32 = getpid()) -> Bool {
        #if os(Linux)
        let targets = Set(databaseSuffixes.map { database.resolvingSymlinksInPath().path + $0 })
        let me = ownPid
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
        return true
        #endif
    }
}

/// Which of Orca's processes run, and whether Orca's database is open, from the system's own
/// `ps` and `lsof` (both replaceable: tests give a fake process list and a fake lsof).
public struct OrcaProcesses: Sendable {
    public var runner: CommandRunning
    /// `ps`, nil when it was not found (then Orca is taken as running).
    public var ps: String?
    /// `lsof`, nil when it was not found (then the database is taken as in use).
    public var lsof: String?
    /// Ask lsof whether the database is open (macOS), instead of reading /proc (Linux).
    public var useLsof: Bool
    public var uid: UInt32
    public var ownPid: Int32

    public init(
        runner: CommandRunning = SystemCommandRunner(), ps: String?, lsof: String?, useLsof: Bool,
        uid: UInt32 = UInt32(getuid()), ownPid: Int32 = getpid()
    ) {
        self.runner = runner
        self.ps = ps
        self.lsof = lsof
        self.useLsof = useLsof
        self.uid = uid
        self.ownPid = ownPid
    }

    public static func system() -> OrcaProcesses {
        let find = { (name: String) in
            ["/bin/\(name)", "/usr/bin/\(name)", "/usr/sbin/\(name)"].first { FileManager.default.isExecutableFile(atPath: $0) }
        }
        #if os(macOS)
        return OrcaProcesses(ps: find("ps"), lsof: find("lsof"), useLsof: true)
        #else
        return OrcaProcesses(ps: find("ps"), lsof: find("lsof"), useLsof: false)
        #endif
    }

    /// Whether Orca's server or app runs for this user (true when `ps` cannot tell).
    public func orcaRuns() -> Bool {
        guard let ps else { return true }
        let r = runner.run(ps, ["-A", "-o", "pid=", "-o", "uid=", "-o", "args="], env: nil, timeout: 15)
        guard r.succeeded else { return true }
        return !Self.orcaServerPids(r.stdout, uid: uid, ownPid: ownPid).isEmpty
    }

    /// Pure rule (tested): the pids in a `ps -o pid=,uid=,args=` listing that are this user's
    /// Orca server or app. Orca's agent daemon, terminal host and provider helpers are not:
    /// they never open the profile state, and they keep Orca's chats alive while Orca restarts.
    static func orcaServerPids(_ listing: String, uid: UInt32, ownPid: Int32) -> [Int32] {
        listing.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = Int32(fields[0]), let owner = UInt32(fields[1]),
                owner == uid, pid != ownPid, isOrcaServer(String(fields[2]))
            else { return nil }
            return pid
        }
    }

    /// Pure rule (tested): a command line of Orca's server (`orcad-server.js`, or `orca-ide
    /// serve` that supervises it) or of the Orca app's main program.
    static func isOrcaServer(_ args: String) -> Bool {
        let helpers = ["-entry.js", "-entry.cjs", "orca-provider-exec", "orca-terminal-host", "--type="]
        if helpers.contains(where: { args.contains($0) }) { return false }
        if args.contains("/orcad/orcad-server.js") || args.contains("/Orca.app/Contents/MacOS/") { return true }
        let words = args.split(separator: " ").map(String.init)
        guard let serve = words.firstIndex(of: "serve"), serve > 0 else { return false }
        return words[..<serve].contains { $0.hasSuffix("/orca-ide") || $0.hasSuffix("/orcad/out/cli/index.js") }
    }

    /// Whether another process has `database` (or its -wal or -shm) open. With lsof, an answer
    /// lsof could not give (not found, failed, timed out) counts as open.
    public func databaseInUse(_ database: URL) -> Bool {
        guard useLsof else { return OrcaSetup.isOpenByAnotherProcess(database, ownPid: ownPid) }
        guard let lsof else { return true }
        let files = OrcaSetup.databaseSuffixes.map { database.path + $0 }.filter { FileManager.default.fileExists(atPath: $0) }
        guard !files.isEmpty else { return false }
        return Self.lsofSaysOpen(runner.run(lsof, ["-t", "--"] + files, env: nil, timeout: 20), ownPid: ownPid)
    }

    /// Pure rule (tested): lsof -t lists the pids that have the files open and exits 0; it
    /// exits 1 with nothing written when none has. Anything else is a failure, taken as open.
    static func lsofSaysOpen(_ r: CommandResult, ownPid: Int32) -> Bool {
        if r.timedOut { return true }
        let pids = r.stdout.split(whereSeparator: \.isWhitespace).map(String.init)
        if r.status == 0 { return pids.contains { Int32($0) != ownPid } || pids.isEmpty }
        return !(r.status == 1 && pids.isEmpty && r.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
