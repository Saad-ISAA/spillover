import Foundation
import XCTest
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

@testable import SpilloverCore

/// Orca: `spillover orca on|off|status` against a fake profile-state.db made in a temporary home
/// with Orca 1.4's schema, recognising Orca's chats from fake process trees, and moving and
/// resuming them through a fake `orca-ide`. No real Orca is ever reached or changed.
final class OrcaTests: XCTestCase {
    private var boxes: [Sandbox] = []

    /// The settings document a fresh Orca profile might hold: compact, with unicode, nested
    /// objects, another agent's override and Orca's own Claude logins.
    static let originalSettings = #"{"theme":"dark","fontFamily":"Fira Code – mono","agentCmdOverrides":{"codex":"/opt/codex"},"claudeManagedAccounts":[{"id":"acc-1","email":"someone@example.invalid","configDir":"/x/acc-1"}],"activeClaudeManagedAccountId":"acc-1","nested":{"a":[1,2,{"b":null}],"agentCmdOverrides":{"claude":"inner"}},"unicode":"é😀","empty":{},"last":true}"#

    // MARK: Fake Orca

    final class FakeService: OrcaServiceControl, @unchecked Sendable {
        var running: Bool
        var startFailures = 0
        var logText = ""
        var hasLog = true
        /// Like Restart=always: after a failed start the service comes back by itself and a stop
        /// does not hold.
        var respawns = false
        /// Runs on each stop (as if Orca wrote something just before it stopped).
        var onStop: (() -> Void)?
        private(set) var calls: [String] = []

        init(running: Bool = true) { self.running = running }

        var name: String? { "a fake service" }
        func isRunning() -> Bool { running }
        func stop() throws {
            calls.append("stop")
            onStop?()
            if !(respawns && calls.filter({ $0 == "start" }).count > 0) { running = false }
        }
        func start() throws {
            calls.append("start")
            if startFailures > 0 {
                startFailures -= 1
                if respawns { running = true }
                throw OrcaServiceError("start failed")
            }
            running = true
        }
        func log(since: Date) -> String { logText }
    }

    struct Fixture {
        let box: Sandbox
        let env: SBEnvironment
        let paths: OrcaPaths
        let database: URL
    }

    /// A temporary home with Orca's data folder, its profile index and one profile database.
    private func fixture(settings: String = OrcaTests.originalSettings, badHash: Bool = false) throws -> Fixture {
        let box = try Sandbox()
        boxes.append(box)
        let data = try box.mkdir(".config/orca")
        var env = box.env
        env.processEnv = ["ORCA_USER_DATA_PATH": data.path, "PATH": "/usr/bin:/bin"]
        let paths = OrcaPaths(dataDir: data)
        try box.write(".config/orca/orca-profile-index.json", #"{"schemaVersion":1,"activeProfileId":"local-default","profiles":[{"id":"local-default","name":"Personal"}]}"#)
        _ = try box.mkdir(".config/orca/profiles/local-default")
        let database = paths.stateDatabase("local-default")
        try Self.makeDatabase(database, settings: settings, badHash: badHash)
        return Fixture(box: box, env: env, paths: paths, database: database)
    }

    static func makeDatabase(_ url: URL, settings: String, badHash: Bool = false) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let hash = badHash ? String(repeating: "0", count: 64) : OrcaProfileState.contentHash(settings)
        let quoted = settings.replacingOccurrences(of: "'", with: "''")
        let sql = """
            PRAGMA journal_mode=WAL;
            CREATE TABLE profile_state_meta (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL);
            CREATE TABLE profile_state_documents (
              domain TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL,
              domain_version INTEGER NOT NULL, revision INTEGER NOT NULL,
              updated_at INTEGER NOT NULL, content_hash TEXT NOT NULL);
            CREATE TABLE profile_state_document_parts_meta (
              domain TEXT PRIMARY KEY NOT NULL, domain_version INTEGER NOT NULL, revision INTEGER NOT NULL,
              updated_at INTEGER NOT NULL, content_hash TEXT NOT NULL, legacy_revision INTEGER);
            INSERT INTO profile_state_meta VALUES ('profile_id', 'local-default'), ('revision', '131');
            INSERT INTO profile_state_documents VALUES ('settings', '\(quoted)', 1, 61, 1797199982348, '\(hash)');
            INSERT INTO profile_state_documents VALUES ('ui', '{"x":1}', 1, 131, 1797254391679, '\(OrcaProfileState.contentHash(#"{"x":1}"#))');
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }

    /// Every column of a document row, as text.
    private func row(_ database: URL, _ domain: String) -> [String] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT payload, domain_version, revision, updated_at, content_hash FROM profile_state_documents WHERE domain = ?1", -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, domain, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(stmt) == SQLITE_ROW else { return [] }
        return (0..<5).map { String(cString: sqlite3_column_text(stmt, $0)) }
    }

    private func metaRevision(_ database: URL) -> String? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT value FROM profile_state_meta WHERE key = 'revision'", -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return String(cString: sqlite3_column_text(stmt, 0))
    }

    private let clock = Date(timeIntervalSince1970: 1_800_000_000.123)

    private func setup(
        _ f: Fixture, service: FakeService?, serves: Bool = true,
        copyFile: @escaping (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) -> OrcaSetup {
        OrcaSetup(
            env: f.env, paths: f.paths, service: .some(service), serves: { serves }, orcaRunsOutsideService: { serves },
            now: { [clock] in clock }, sleep: { _ in }, databaseInUse: { _ in false }, startTimeout: 4, copyFile: copyFile)
    }

    private func settings(_ f: Fixture) throws -> String { try OrcaProfileState(database: f.database).readSettings().payload }

    // MARK: on / off

    func testOnSetsTheShimAndSearchAndOffPutsBackEveryByte() throws {
        let f = try fixture()
        let service = FakeService()
        let report = try setup(f, service: service).on()
        XCTAssertEqual(report.outcome, "on")
        XCTAssertEqual(service.calls, ["stop", "start"])
        let shim = f.env.paths.shimsDir.appendingPathComponent("claude").path
        XCTAssertTrue(report.routesThroughSpillover)
        XCTAssertTrue(report.sessionSearch)
        XCTAssertEqual(report.claudeCommand, shim)
        XCTAssertEqual(report.profile, "local-default")
        XCTAssertEqual(report.profileSource, "activeProfileId")

        let on = try settings(f)
        XCTAssertTrue(on.contains(#""agentCmdOverrides":{"codex":"/opt/codex","claude":"\#(shim)"}"#), on)
        XCTAssertTrue(on.hasSuffix(#","last":true,"aiVaultSearch":{"enabled":true,"historyDays":null}}"#), on)
        // The nested object that happens to share the name is not touched.
        XCTAssertTrue(on.contains(#""nested":{"a":[1,2,{"b":null}],"agentCmdOverrides":{"claude":"inner"}}"#))

        // Hash and revision as Orca checks them.
        let r = row(f.database, "settings")
        XCTAssertEqual(r[0], on)
        XCTAssertEqual(r[1], "1")
        XCTAssertEqual(r[2], "132")
        XCTAssertEqual(r[3], "1800000000123")
        XCTAssertEqual(r[4], OrcaProfileState.contentHash(on))
        XCTAssertEqual(metaRevision(f.database), "132")
        XCTAssertEqual(row(f.database, "ui")[2], "131", "other documents keep their revision")

        // The accounts' folders are in Orca's search list.
        let list = try String(contentsOf: f.paths.observedClaudeConfigDirs, encoding: .utf8)
        XCTAssertEqual(list, "[\"\(f.box.home.appendingPathComponent(".claude").path)\"]")
        XCTAssertNotNil(OrcaSetupRecordStore(env: f.env).load())
        XCTAssertNotNil(report.backup)
        XCTAssertTrue(FileManager.default.fileExists(atPath: report.backup! + "/profile-state.db"))

        let off = try setup(f, service: service).off()
        XCTAssertEqual(off.outcome, "off")
        XCTAssertEqual(service.calls, ["stop", "start", "stop", "start"])
        XCTAssertEqual(try settings(f), Self.originalSettings, "every byte is back")
        XCTAssertEqual(row(f.database, "settings")[2], "133")
        XCTAssertEqual(metaRevision(f.database), "133")
        XCTAssertEqual(row(f.database, "settings")[4], OrcaProfileState.contentHash(Self.originalSettings))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.paths.observedClaudeConfigDirs.path))
        XCTAssertNil(OrcaSetupRecordStore(env: f.env).load())
        XCTAssertFalse(off.routesThroughSpillover)
    }

    func testThePayloadStaysCompactAndOnlyTheTwoKeysChange() throws {
        let f = try fixture()
        try setup(f, service: FakeService()).on()
        let on = try settings(f)
        // Compact: no whitespace was added anywhere.
        XCTAssertEqual(on.filter { $0 == " " }.count, Self.originalSettings.filter { $0 == " " }.count)
        XCTAssertFalse(on.contains("\n"))
        // With the two keys taken out of both, the rest is byte for byte the same.
        func without(_ s: String) throws -> String {
            try CompactJSON.removing("aiVaultSearch", from: CompactJSON.removing("agentCmdOverrides", from: s))
        }
        XCTAssertEqual(try without(on), try without(Self.originalSettings))
        // Orca's own Claude logins are exactly as they were.
        XCTAssertEqual(CompactJSON.raw("claudeManagedAccounts", in: on), CompactJSON.raw("claudeManagedAccounts", in: Self.originalSettings))
        XCTAssertEqual(CompactJSON.raw("activeClaudeManagedAccountId", in: on), #""acc-1""#)
    }

    func testOnWithoutOverridesAddsThemAndOffRemovesThem() throws {
        let original = #"{"theme":"dark","claudeManagedAccounts":[]}"#
        let f = try fixture(settings: original)
        try setup(f, service: FakeService()).on()
        let shim = CompactJSON.string(f.env.paths.shimsDir.appendingPathComponent("claude").path)
        XCTAssertEqual(
            try settings(f),
            #"{"theme":"dark","claudeManagedAccounts":[],"agentCmdOverrides":{"claude":\#(shim)},"aiVaultSearch":{"enabled":true,"historyDays":null}}"#)
        try setup(f, service: FakeService()).off()
        XCTAssertEqual(try settings(f), original)
    }

    func testOnAndOffAreIdempotent() throws {
        let f = try fixture()
        let service = FakeService()
        try setup(f, service: service).on()
        let again = try setup(f, service: service).on()
        XCTAssertEqual(again.outcome, "alreadyOn")
        XCTAssertEqual(service.calls, ["stop", "start"], "nothing to change: Orca is not restarted")
        XCTAssertEqual(row(f.database, "settings")[2], "132")

        try setup(f, service: service).off()
        let offAgain = try setup(f, service: service).off()
        XCTAssertEqual(offAgain.outcome, "alreadyOff")
        XCTAssertEqual(service.calls, ["stop", "start", "stop", "start"])
        XCTAssertEqual(try settings(f), Self.originalSettings)
    }

    func testOnRollsBackWhenOrcaDoesNotStart() throws {
        let f = try fixture()
        let before = try Data(contentsOf: f.database)
        let service = FakeService()
        service.startFailures = 1
        XCTAssertThrowsError(try setup(f, service: service).on())
        // Stopped, failed to start, stopped (already), backup restored, started again.
        XCTAssertEqual(service.calls, ["stop", "start", "stop", "start"])
        XCTAssertTrue(service.running)
        XCTAssertEqual(try Data(contentsOf: f.database), before)
        XCTAssertEqual(try settings(f), Self.originalSettings)
        XCTAssertEqual(metaRevision(f.database), "131")
        XCTAssertNil(OrcaSetupRecordStore(env: f.env).load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.paths.observedClaudeConfigDirs.path))
    }

    func testOnRollsBackWhenOrcaReportsACorruptDocument() throws {
        let f = try fixture()
        try f.box.write(".config/orca/claude-observed-config-dirs.json", #"["/somewhere/else"]"#)
        let service = FakeService()
        service.logText = "[profile-state] ProfileStateDocumentCorruptionError code=corrupt-document settings"
        XCTAssertThrowsError(try setup(f, service: service).on()) { error in
            XCTAssertEqual(error as? OrcaSetup.Failure, .corruptDocument)
        }
        XCTAssertEqual(try settings(f), Self.originalSettings)
        XCTAssertEqual(metaRevision(f.database), "131")
        XCTAssertEqual(try String(contentsOf: f.paths.observedClaudeConfigDirs, encoding: .utf8), #"["/somewhere/else"]"#)
        XCTAssertNil(OrcaSetupRecordStore(env: f.env).load())
        XCTAssertTrue(service.running)
    }

    func testOnRollsBackWhenOrcaNeverServes() throws {
        let f = try fixture()
        let service = FakeService()
        XCTAssertThrowsError(try setup(f, service: service, serves: false).on())
        XCTAssertEqual(try settings(f), Self.originalSettings)
        XCTAssertNil(OrcaSetupRecordStore(env: f.env).load())
    }

    func testAFailedOffKeepsTheRecordSoItCanBeTriedAgain() throws {
        let f = try fixture()
        try setup(f, service: FakeService()).on()
        let onPayload = try settings(f)
        let service = FakeService()
        service.startFailures = 1
        XCTAssertThrowsError(try setup(f, service: service).off())
        XCTAssertEqual(try settings(f), onPayload)
        XCTAssertNotNil(OrcaSetupRecordStore(env: f.env).load())
    }

    func testACorruptProfileIsLeftAloneAndOrcaKeepsRunning() throws {
        let f = try fixture(badHash: true)
        let service = FakeService()
        XCTAssertThrowsError(try setup(f, service: service).on())
        XCTAssertEqual(service.calls, [], "Orca is never stopped for a profile Spillover will not change")
        XCTAssertNil(OrcaSetupRecordStore(env: f.env).load())
    }

    func testOrcaNotRunningIsChangedButNotStarted() throws {
        let f = try fixture()
        let service = FakeService(running: false)
        let report = try setup(f, service: service).on()
        XCTAssertEqual(service.calls, [])
        XCTAssertTrue(report.message.contains("start Orca"))
        XCTAssertTrue(report.routesThroughSpillover)
    }

    func testRunningOrcaWithoutAServiceIsRefused() throws {
        let f = try fixture()
        // A fake orca-ide so Orca counts as found and running.
        try f.box.write("tools/orca-ide", "#!/bin/sh\necho '{\"result\":{\"runtime\":{\"reachable\":true}}}'\n", mode: 0o755)
        var env = f.env
        env.processEnv["PATH"] = f.box.home.appendingPathComponent("tools").path + ":/usr/bin:/bin"
        let fx = Fixture(box: f.box, env: env, paths: f.paths, database: f.database)
        XCTAssertThrowsError(try setup(fx, service: nil, serves: true).on()) { error in
            XCTAssertEqual(error as? OrcaSetup.Failure, .runningUncontrolled)
        }
        XCTAssertEqual(try settings(f), Self.originalSettings)
    }

    func testOffLeavesAValueChangedSinceAlone() throws {
        let f = try fixture()
        try setup(f, service: FakeService()).on()
        // The person pointed Orca at another claude meanwhile.
        try OrcaProfileState(database: f.database).updateSettings { payload in
            let overrides = CompactJSON.raw("agentCmdOverrides", in: payload)!
            return try CompactJSON.setting(
                "agentCmdOverrides", raw: CompactJSON.setting("claude", raw: #""/their/claude""#, in: overrides), in: payload)
        }
        try setup(f, service: FakeService()).off()
        let after = try settings(f)
        XCTAssertTrue(after.contains(#""agentCmdOverrides":{"codex":"/opt/codex","claude":"/their/claude"}"#), after)
        XCTAssertNil(CompactJSON.raw("aiVaultSearch", in: after))
    }

    func testAShimSetByHandBeforeOnStaysAfterOff() throws {
        let box = try Sandbox()
        boxes.append(box)
        let shim = CompactJSON.string(box.env.paths.shimsDir.appendingPathComponent("claude").path)
        let original = #"{"agentCmdOverrides":{"claude":\#(shim)}}"#
        let f = try fixture(settings: original)
        // Same home layout: the shim path is the fixture's own.
        let ownShim = CompactJSON.string(f.env.paths.shimsDir.appendingPathComponent("claude").path)
        try OrcaProfileState(database: f.database).updateSettings { _ in #"{"agentCmdOverrides":{"claude":\#(ownShim)}}"# }
        let before = setup(f, service: FakeService()).status()
        XCTAssertTrue(before.claudeSetByHand)
        XCTAssertTrue(before.message.contains("set by hand"), before.message)
        try setup(f, service: FakeService()).on()
        let on = setup(f, service: FakeService()).status()
        XCTAssertTrue(on.claudeSetByHand, "on found it already set")
        XCTAssertTrue(on.message.contains("set by hand"), on.message)
        try setup(f, service: FakeService()).off()
        XCTAssertEqual(try settings(f), #"{"agentCmdOverrides":{"claude":\#(ownShim)}}"#)
        XCTAssertTrue(setup(f, service: FakeService()).status().message.contains("set by hand"))
    }

    func testOnSetShimIsNotCalledSetByHand() throws {
        let f = try fixture()
        try setup(f, service: FakeService()).on()
        let status = setup(f, service: FakeService()).status()
        XCTAssertFalse(status.claudeSetByHand)
        XCTAssertFalse(status.message.contains("set by hand"))
    }

    // MARK: Review fixes: rollback safety

    func testAFailedStartIsNotUndoneWhileOrcaKeepsRunning() throws {
        let f = try fixture()
        let service = FakeService()
        service.startFailures = 1
        service.respawns = true
        XCTAssertThrowsError(try setup(f, service: service).on()) { error in
            guard case .notUndone(let why, let backup)? = error as? OrcaSetup.Failure else { return XCTFail("\(error)") }
            XCTAssertTrue(why.contains("still running"), why)
            XCTAssertTrue(FileManager.default.fileExists(atPath: backup + "/profile-state.db"))
            XCTAssertTrue(error.localizedDescription.contains(backup))
            XCTAssertFalse(error.localizedDescription.contains("was undone"))
        }
        // The files under the running Orca were not touched by a restore: still the changed ones.
        XCTAssertNotEqual(try settings(f), Self.originalSettings)
        XCTAssertEqual(metaRevision(f.database), "132")
    }

    func testARestoreWhoseCopyFailsSaysSoAndLeavesTheFilesWhole() throws {
        let f = try fixture()
        let service = FakeService()
        service.startFailures = 1
        let failingRestore: (URL, URL) throws -> Void = { from, to in
            if to.path.hasSuffix(OrcaSetup.restoreSuffix) { throw OrcaServiceError("disk full") }
            try FileManager.default.copyItem(at: from, to: to)
        }
        XCTAssertThrowsError(try setup(f, service: service, copyFile: failingRestore).on()) { error in
            guard case .notUndone(let why, _)? = error as? OrcaSetup.Failure else { return XCTFail("\(error)") }
            XCTAssertTrue(why.contains("disk full"), why)
        }
        // Nothing half-restored: the database is the changed one, whole, and no temporary is left.
        let payload = try settings(f)
        XCTAssertTrue(payload.contains("aiVaultSearch"))
        XCTAssertEqual(row(f.database, "settings")[4], OrcaProfileState.contentHash(payload))
        let left = try FileManager.default.contentsOfDirectory(atPath: f.paths.profileDir("local-default").path)
        XCTAssertFalse(left.contains { $0.hasSuffix(OrcaSetup.restoreSuffix) }, "\(left)")
        // The record still says on, so off can undo it later.
        XCTAssertNotNil(OrcaSetupRecordStore(env: f.env).load())
    }

    func testRestorePutsFilesBackAndRemovesOnesTheBackupDidNotHave() throws {
        let f = try fixture()
        let backup = f.box.root.appendingPathComponent("backup", isDirectory: true)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        try Data("old database".utf8).write(to: backup.appendingPathComponent("profile-state.db"))
        try Data("old list".utf8).write(to: backup.appendingPathComponent("claude-observed-config-dirs.json"))
        for (suffix, text) in [("", "new database"), ("-wal", "wal"), ("-shm", "shm")] {
            try Data(text.utf8).write(to: URL(fileURLWithPath: f.database.path + suffix))
        }
        try setup(f, service: FakeService()).restore(backup, database: f.database, paths: f.paths)
        XCTAssertEqual(try String(contentsOf: f.database, encoding: .utf8), "old database")
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.database.path + "-wal"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.database.path + "-shm"))
        XCTAssertEqual(try String(contentsOf: f.paths.observedClaudeConfigDirs, encoding: .utf8), "old list")
    }

    func testCorruptionCheckSaysWhenNoLogCouldBeRead() throws {
        let f = try fixture()
        let withLog = FakeService()
        let report = try setup(f, service: withLog).on()
        XCTAssertEqual(report.corruptionCheck, "passed")
        XCTAssertFalse(report.message.contains("could not be read"))
        let noLog = FakeService()
        noLog.hasLog = false
        let off = try setup(f, service: noLog).off()
        XCTAssertEqual(off.corruptionCheck, "unavailable")
        XCTAssertTrue(off.message.contains("not checked for corrupt-document"), off.message)
    }

    func testFoldersOrcaAddsWhileStoppingAreKeptAndOffTakesOutOnlyItsOwn() throws {
        let f = try fixture()
        let service = FakeService()
        let list = f.paths.observedClaudeConfigDirs
        service.onStop = { try? Data(#"["/orca/saw/this"]"#.utf8).write(to: list) }
        try setup(f, service: service).on()
        let claude = f.box.home.appendingPathComponent(".claude").path
        XCTAssertEqual(try String(contentsOf: list, encoding: .utf8), "[\"\(claude)\",\"/orca/saw/this\"]")
        service.onStop = { try? Data("[\"/orca/later\",\"\(claude)\",\"/orca/saw/this\"]".utf8).write(to: list) }
        try setup(f, service: service).off()
        XCTAssertEqual(try String(contentsOf: list, encoding: .utf8), #"["/orca/later","/orca/saw/this"]"#)
    }

    func testOnAndOffRefuseWhenOrcaNowUsesAnotherProfile() throws {
        let f = try fixture()
        try setup(f, service: FakeService()).on()
        _ = try f.box.mkdir(".config/orca/profiles/second")
        try Self.makeDatabase(f.paths.stateDatabase("second"), settings: "{}")
        try f.box.write(".config/orca/orca-profile-index.json", #"{"activeProfileId":"second"}"#)
        let service = FakeService()
        XCTAssertThrowsError(try setup(f, service: service).on()) {
            XCTAssertEqual($0 as? OrcaSetup.Failure, .otherProfile(recorded: "local-default", active: "second"))
        }
        XCTAssertThrowsError(try setup(f, service: service).off()) {
            XCTAssertEqual($0 as? OrcaSetup.Failure, .otherProfile(recorded: "local-default", active: "second"))
        }
        XCTAssertEqual(service.calls, [])
        XCTAssertEqual(try OrcaProfileState(database: f.paths.stateDatabase("second")).readSettings().payload, "{}")
    }

    func testOffRefusesARecordWithABadProfileId() throws {
        let f = try fixture()
        try setup(f, service: FakeService()).on()
        var record = OrcaSetupRecordStore(env: f.env).load()!
        record.profileId = "../escape"
        try OrcaSetupRecordStore(env: f.env).save(record)
        XCTAssertThrowsError(try setup(f, service: FakeService()).off()) {
            guard case .badRecord? = $0 as? OrcaSetup.Failure else { return XCTFail("\($0)") }
        }
    }

    func testOffUsesTheOrcaFolderOnChanged() throws {
        let f = try fixture()
        try setup(f, service: FakeService()).on()
        // A setup pointed at another (empty) Orca folder still undoes the recorded one.
        let elsewhere = OrcaSetup(
            env: f.env, paths: OrcaPaths(dataDir: f.box.root.appendingPathComponent("nowhere")), service: .some(FakeService()),
            serves: { true }, orcaRunsOutsideService: { false }, now: { [clock] in clock }, sleep: { _ in },
            databaseInUse: { _ in false }, startTimeout: 4)
        try elsewhere.off()
        XCTAssertEqual(try settings(f), Self.originalSettings)
    }

    func testOnlyALaunchAgentRunningOrcaIsPicked() {
        XCTAssertFalse(LaunchdOrcaService.isOrcaProgram(["Label": "com.orcaslicer.helper", "ProgramArguments": ["/Applications/OrcaSlicer.app/Contents/MacOS/OrcaSlicer"]]))
        XCTAssertFalse(LaunchdOrcaService.isOrcaProgram(["Label": "orca.serve"]))
        XCTAssertTrue(LaunchdOrcaService.isOrcaProgram(["Label": "dev.orca.serve", "ProgramArguments": ["/Applications/Orca.app/Contents/MacOS/Orca", "serve"]]))
        XCTAssertTrue(LaunchdOrcaService.isOrcaProgram(["Label": "x", "Program": "/Users/u/.config/orca/cli/bin/orca-ide"]))
    }

    func testRunningOrcaIsNeverEditedWithoutAService() throws {
        let f = try fixture()
        let s = OrcaSetup(
            env: f.env, paths: f.paths, service: .some(nil), serves: { false }, orcaRunsOutsideService: { true },
            now: { [clock] in clock }, sleep: { _ in }, databaseInUse: { _ in false }, startTimeout: 4)
        XCTAssertThrowsError(try s.on()) { XCTAssertEqual($0 as? OrcaSetup.Failure, .runningUncontrolled) }
        XCTAssertEqual(try settings(f), Self.originalSettings)
    }

    func testStatusReadsWithoutChanging() throws {
        let f = try fixture()
        let service = FakeService()
        let status = setup(f, service: service).status()
        XCTAssertEqual(status.outcome, "status")
        XCTAssertTrue(status.installed)
        XCTAssertEqual(status.running, true)
        XCTAssertFalse(status.on)
        XCTAssertFalse(status.routesThroughSpillover)
        XCTAssertFalse(status.sessionSearch)
        XCTAssertEqual(service.calls, [])
        XCTAssertEqual(row(f.database, "settings")[2], "61")
    }

    func testTheActiveProfileComesFromTheIndexOrTheOnlyProfile() throws {
        let f = try fixture()
        XCTAssertEqual(f.paths.activeProfile(), OrcaPaths.ActiveProfile(id: "local-default", source: "activeProfileId"))
        try FileManager.default.removeItem(at: f.paths.profileIndex)
        XCTAssertEqual(f.paths.activeProfile(), OrcaPaths.ActiveProfile(id: "local-default", source: "onlyProfile"))
        _ = try f.box.mkdir(".config/orca/profiles/second")
        try Self.makeDatabase(f.paths.stateDatabase("second"), settings: "{}")
        XCTAssertNil(f.paths.activeProfile(), "two profiles and no index: Spillover does not guess")
        try f.box.write(".config/orca/orca-profile-index.json", #"{"activeProfileId":"../../etc"}"#)
        XCTAssertNil(f.paths.activeProfile())
    }

    func testCompactEditsKeepEveryOtherByte() throws {
        XCTAssertEqual(try CompactJSON.setting("b", raw: "2", in: #"{"a":1}"#), #"{"a":1,"b":2}"#)
        XCTAssertEqual(try CompactJSON.setting("b", raw: "2", in: "{}"), #"{"b":2}"#)
        XCTAssertEqual(try CompactJSON.setting("a", raw: #""x""#, in: #"{"a":1,"b":[1, 2]}"#), #"{"a":"x","b":[1, 2]}"#)
        XCTAssertEqual(try CompactJSON.removing("a", from: #"{"a":1,"b":2}"#), #"{"b":2}"#)
        XCTAssertEqual(try CompactJSON.removing("b", from: #"{"a":1,"b":2}"#), #"{"a":1}"#)
        XCTAssertEqual(try CompactJSON.removing("a", from: #"{"a":1}"#), "{}")
        XCTAssertEqual(CompactJSON.string("/Users/x/.spillover/shims/claude"), #""/Users/x/.spillover/shims/claude""#)
    }

    func testCorruptionIsReadFromTheLog() {
        XCTAssertTrue(OrcaSetup.reportsCorruption("error code=corrupt-document"))
        XCTAssertTrue(OrcaSetup.reportsCorruption("Profile state document hash mismatch: settings"))
        XCTAssertFalse(OrcaSetup.reportsCorruption("ready on port 6768"))
    }

    // MARK: Recognising Orca's chats

    func testOrcaProcessesAreRecognisedByTheirFolderNotTheirName() {
        XCTAssertTrue(Orca.isOrcaProcess(ProcessAncestor(name: "orca-terminal-h", path: "/opt/orca-server/orcad/bin/orca-terminal-host")))
        XCTAssertTrue(Orca.isOrcaProcess(ProcessAncestor(name: "orca-provider-e", path: "/opt/orca-server/orcad/bin/orca-provider-exec")))
        XCTAssertTrue(Orca.isOrcaProcess(ProcessAncestor(name: "orca-ide", path: "/Users/u/.config/orca/cli/bin/orca-ide")))
        // A name alone never counts.
        for name in ["orcad", "orca-ide", "orca-agents", "orca-terminal-h", "orca-provider-e"] {
            XCTAssertFalse(Orca.isOrcaProcess(ProcessAncestor(name: name, path: nil)), name)
        }
        XCTAssertFalse(Orca.isOrcaProcess(ProcessAncestor(name: "orcad", path: "/opt/cadence/OrCAD/tools/bin/orcad")), "OrCAD")
        XCTAssertFalse(Orca.isOrcaProcess(ProcessAncestor(name: "orca-slicer", path: "/usr/bin/orca-slicer")))
        XCTAssertFalse(Orca.isOrcaProcess(ProcessAncestor(name: "OrcaSlicer", path: "/Applications/OrcaSlicer.app/Contents/MacOS/OrcaSlicer")))
        XCTAssertTrue(Orca.isOrcaProcess(ProcessAncestor(name: "node", path: "/opt/orca-server/runtimes/node-1/bin/node")))
        XCTAssertTrue(Orca.isOrcaProcess(ProcessAncestor(name: "Orca", path: "/Applications/Orca.app/Contents/MacOS/Orca")))
        XCTAssertFalse(Orca.isOrcaProcess(ProcessAncestor(name: "orca", path: "/usr/bin/orca")), "GNOME's screen reader")
        XCTAssertFalse(Orca.isOrcaProcess(ProcessAncestor(name: "bash", path: "/usr/bin/bash")))
        XCTAssertFalse(Orca.isOrcaProcess(ProcessAncestor(name: "code", path: "/usr/share/code/code")))
    }

    func testAChatIsOrcasOnlyWhenAParentIsOrca() {
        let env = ["ORCA_AGENT_SESSION_ID": "C6AD775B-5050-4C50-ABEC-E0A54EC88231", "ORCA_STRUCTURED_SESSION": "1"]
        let orcaTree = [
            ProcessAncestor(name: "orca-provider-e", path: "/opt/orca-server/orcad/bin/orca-provider-exec"),
            ProcessAncestor(name: "orca-agents", path: "/opt/orca-server/runtimes/node/bin/node"),
        ]
        XCTAssertEqual(
            Orca.chat(environment: env, ancestors: orcaTree),
            OrcaChat(sessionId: "c6ad775b-5050-4c50-abec-e0a54ec88231", structured: true))
        // The variables alone (copied into a terminal started from an Orca chat) do not count.
        XCTAssertNil(Orca.chat(environment: env, ancestors: [ProcessAncestor(name: "bash", path: "/usr/bin/bash")]))
        // A claude typed into an Orca terminal: Orca's, but not a chat Orca restarts.
        let terminal = Orca.chat(environment: [:], ancestors: [ProcessAncestor(name: "bash", path: "/bin/bash"), ProcessAncestor(name: "orca-terminal-h", path: "/opt/orca-server/orcad/bin/orca-terminal-host")])
        XCTAssertEqual(terminal, OrcaChat(sessionId: nil, structured: false))
        XCTAssertFalse(terminal!.isChat)
        XCTAssertNil(Orca.bareSessionId("not-a-uuid"))
        XCTAssertEqual(Orca.bareSessionId("orca_session_id:c6ad775b-5050-4c50-abec-e0a54ec88231"), "c6ad775b-5050-4c50-abec-e0a54ec88231")
    }

    func testTheParentChainIsWalkedThroughAFakeProcessTree() {
        let tree: [Int32: (ppid: Int32, name: String, path: String?)] = [
            100: (90, "claude", "/Users/u/.local/bin/claude"),
            90: (80, "orca-provider-e", "/opt/orca-server/orcad/bin/orca-provider-exec"),
            80: (1, "orca-agents", "/opt/orca-server/runtimes/node/bin/node"),
            1: (0, "systemd", "/usr/lib/systemd/systemd"),
        ]
        let chain = SessionScanner.ancestors(of: 100, limit: 12) { tree[$0] }
        XCTAssertEqual(chain.map(\.name), ["orca-provider-e", "orca-agents"])
        XCTAssertNotNil(Orca.chat(environment: [:], ancestors: chain))
        // A loop in a (broken) tree ends the walk.
        let loop: [Int32: (ppid: Int32, name: String, path: String?)] = [5: (6, "a", nil), 6: (5, "b", nil)]
        XCTAssertEqual(SessionScanner.ancestors(of: 5, limit: 12) { loop[$0] }.map(\.name), ["b"])
        // A VS Code chat is not Orca's.
        let vscode: [Int32: (ppid: Int32, name: String, path: String?)] = [10: (9, "claude", nil), 9: (2, "code", "/usr/share/code/code"), 2: (1, "systemd", nil)]
        XCTAssertNil(Orca.chat(environment: [:], ancestors: SessionScanner.ancestors(of: 10, limit: 12) { vscode[$0] }))
    }

    func testStatLinesAndKeptVariablesAreParsed() {
        XCTAssertEqual(SessionScanner.parseStat("1234 (orca-provider-e) S 99 1234 1234 0 -1")?.ppid, 99)
        let odd = SessionScanner.parseStat("7 (a (b) c) R 3 7 7")
        XCTAssertEqual(odd?.name, "a (b) c")
        XCTAssertEqual(odd?.ppid, 3)
        let environ = Array("ORCA_AGENT_SESSION_ID=c6ad775b-5050-4c50-abec-e0a54ec88231\0ORCA_STRUCTURED_SESSION=1\0ORCA_PAIRING_CODE=secret\0".utf8)
        let parsed = SessionScanner.parseProcFiles(cmdline: Array("claude\0".utf8), environ: environ)
        XCTAssertEqual(parsed.env, ["ORCA_AGENT_SESSION_ID": "c6ad775b-5050-4c50-abec-e0a54ec88231", "ORCA_STRUCTURED_SESSION": "1"])
    }

    func testAgentListAndStatusAreParsed() {
        let list = #"{"id":"x","ok":true,"result":{"agents":[{"orcaSessionId":"c6ad775b-5050-4c50-abec-e0a54ec88231","kind":"chat","agent":"claude","state":"done","title":"t","lastAssistantMessage":"secret text"},{"orcaSessionId":null,"kind":"terminal","agent":"claude","state":"blocked"}],"truncated":false}}"#
        let agents = Orca.parseAgents(list)
        XCTAssertEqual(agents.count, 2)
        XCTAssertEqual(agents[0], Orca.Agent(sessionId: "c6ad775b-5050-4c50-abec-e0a54ec88231", kind: "chat", agent: "claude", state: "done"))
        XCTAssertTrue(agents[0].isChat)
        XCTAssertNil(agents[1].sessionId)
        XCTAssertTrue(agents[1].needsAPerson)
        XCTAssertTrue(Orca.parseServes(#"{"ok":true,"result":{"runtime":{"state":"ready","reachable":true}}}"#))
        XCTAssertFalse(Orca.parseServes(#"{"ok":false}"#))
    }

    // MARK: A fake orca-ide

    private let chatSession = "c6ad775b-5050-4c50-abec-e0a54ec88231"
    private let terminalSession = "d7be886c-6161-4d61-bcfd-f1b65fd99342"

    /// A sandbox with a fake `orca-ide` that lists one chat and one terminal agent (state from
    /// `ORCA_CHAT_STATE`), and records every call.
    private func fakeOrcaIDE() throws -> (Sandbox, SBEnvironment, URL) {
        let box = try Sandbox()
        boxes.append(box)
        let log = box.root.appendingPathComponent("orca-ide.log")
        try box.write("tools/orca-ide", """
            #!/bin/sh
            { for a in "$@"; do printf '%s\\037' "$a"; done; printf '\\n'; } >> "$ORCA_LOG"
            if [ "$1" = agent ] && [ "$2" = list ]; then
              printf '{"ok":true,"result":{"agents":[{"orcaSessionId":"\(chatSession)","kind":"chat","agent":"claude","state":"%s"},{"orcaSessionId":"\(terminalSession)","kind":"terminal","agent":"claude","state":"done"}]}}\\n' "${ORCA_CHAT_STATE:-done}"
            fi
            if [ "$1" = agent ] && [ "$2" = send ]; then echo '{"ok":true}'; fi
            """, mode: 0o755)
        var env = box.env
        env.processEnv = [
            "PATH": box.home.appendingPathComponent("tools").path + ":/usr/bin:/bin", "ORCA_LOG": log.path,
            "ORCA_USER_DATA_PATH": box.home.appendingPathComponent(".config/orca").path,
        ]
        return (box, env, log)
    }

    private func calls(_ log: URL) -> [[String]] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map {
            $0.split(separator: "\u{1F}", omittingEmptySubsequences: true).map(String.init)
        }
    }

    func testSendGoesOnlyToAnOpenOrcaChat() throws {
        let (_, env, log) = try fakeOrcaIDE()
        let orca = Orca(env: env)
        try orca.send("hello", toChat: chatSession)
        XCTAssertEqual(calls(log).last, ["agent", "send", "orca_session_id:\(chatSession)", "hello", "--json"])
        XCTAssertThrowsError(try orca.send("hello", toChat: terminalSession)) { XCTAssertEqual($0 as? Orca.Failure, .noSuchChat) }
        XCTAssertThrowsError(try orca.send("hello", toChat: "0f3c2a1b-1111-4222-8333-944455556666"))
        XCTAssertThrowsError(try orca.send("--now", toChat: chatSession), "never anything orca-ide could read as an option")
        XCTAssertEqual(calls(log).filter { $0.count > 1 && $0[1] == "send" }.count, 1, "only the chat was sent to")
    }

    // MARK: Moving and resuming

    private let conversation = "0f3c2a1b-1111-4222-8333-944455556666"

    private func orcaSession(pid: Int32 = 4242, configDir: String? = nil, structured: Bool = true) -> RunningSession {
        RunningSession(
            pid: pid, executable: "/Users/u/.local/bin/claude", cwd: "/Users/example/app", configDir: configDir,
            spilloverProfile: nil, startedAt: Date(), conversationId: conversation,
            orca: OrcaChat(sessionId: chatSession, structured: structured))
    }

    func testAnOrcaChatMovesLikeAPanelChatWhenOrcaIsOn() {
        let work = Profile(id: "work", displayName: "Work", configDir: "/Users/example/.spillover/profiles/work")
        let profiles = [Profile.builtInDefault(), work]
        let stale = SessionAssessment(session: orcaSession(), actualProfileId: Profile.defaultID, state: .stale(expected: "work"))
        let start = ChatMover.check(
            stale, automatic: false, profiles: profiles, demo: false, inProgress: false,
            editorConnected: { _ in false }, loggedOut: { _ in false }, orca: true)
        guard case .start(let request) = start else { return XCTFail("\(start)") }
        XCTAssertEqual(request.conversationId, conversation)
        XCTAssertEqual(request.target.id, "work")
        let off = ChatMover.check(
            stale, automatic: false, profiles: profiles, demo: false, inProgress: false,
            editorConnected: { _ in false }, loggedOut: { _ in false }, orca: false)
        guard case .error = off else { return XCTFail("\(off)") }
        XCTAssertEqual(
            ChatMover.check(
                stale, automatic: true, profiles: profiles, demo: false, inProgress: false,
                editorConnected: { _ in false }, loggedOut: { _ in false }, orca: false), .skip)
        // A claude typed into an Orca terminal is a terminal chat, as before.
        let terminal = SessionAssessment(session: orcaSession(structured: false), actualProfileId: Profile.defaultID, state: .stale(expected: "work"))
        guard case .info = ChatMover.check(
            terminal, automatic: false, profiles: profiles, demo: false, inProgress: false,
            editorConnected: { _ in false }, loggedOut: { _ in false }, orca: true)
        else { return XCTFail() }
    }

    func testAutomaticMovesTakeOrcaChatsOnlyWithOrcaOn() {
        var policy = AutoPolicy()
        policy.moveOpenChats = true
        let stale = SessionAssessment(session: orcaSession(), actualProfileId: Profile.defaultID, state: .stale(expected: "work"))
        let auto = Route(folder: "/Users/example/app", profileId: Profile.autoID)
        let work = Profile(id: "work", displayName: "Work", configDir: "/w")
        let resolution: (String) -> Resolution = { _ in .routed(profile: work, route: auto) }
        XCTAssertEqual(ChatMover.automaticCandidates([stale], policy: policy, moves: [:], snapshots: [:], now: Date(), resolution: resolution).count, 0)
        XCTAssertEqual(ChatMover.automaticCandidates([stale], policy: policy, moves: [:], snapshots: [:], now: Date(), resolution: resolution, orca: true).count, 1)
    }

    final class FakeClient: OrcaChatClient, @unchecked Sendable {
        var state = "done"
        var listed = true
        private(set) var sent: [(String, String)] = []
        func chatState(_ sessionId: String) -> Orca.Agent? {
            listed ? Orca.Agent(sessionId: sessionId, kind: "chat", agent: "claude", state: state) : nil
        }
        func send(_ text: String, toChat sessionId: String) throws { sent.append((text, sessionId)) }
    }

    final class Ended: @unchecked Sendable { var pids: [Int32] = [] }

    private func stop(_ profileId: String) -> LimitStop {
        LimitStop(
            conversationId: conversation, cwd: "/Users/example/app", title: "Fix it", stoppedAt: Date(), profileId: profileId,
            transcript: URL(fileURLWithPath: "/dev/null"), entrypoint: "orca")
    }

    func testResumingOnItsOwnAccountSendsTheMessageOnly() throws {
        let box = try Sandbox()
        boxes.append(box)
        let client = FakeClient()
        let ended = Ended()
        let session = orcaSession()
        let chats = OrcaChats(env: box.env, client: client, sessions: { [session] }, end: { ended.pids.append($0.pid); return true })
        XCTAssertEqual(chats.resume(stop(Profile.defaultID), target: Profile.builtInDefault(), profiles: [Profile.builtInDefault()]), .resumed)
        XCTAssertEqual(client.sent.map(\.0), [LimitStops.message])
        XCTAssertEqual(client.sent.map(\.1), [chatSession])
        XCTAssertEqual(ended.pids, [])
    }

    func testResumingOnAnotherAccountEndsTheProcessFirst() throws {
        let box = try Sandbox()
        boxes.append(box)
        let work = Profile(id: "work", displayName: "Work", configDir: "/Users/example/.spillover/profiles/work")
        let client = FakeClient()
        let ended = Ended()
        let session = orcaSession()
        let chats = OrcaChats(env: box.env, client: client, sessions: { [session] }, end: { ended.pids.append($0.pid); return true })
        XCTAssertEqual(chats.resume(stop(Profile.defaultID), target: work, profiles: [Profile.builtInDefault(), work]), .resumed)
        XCTAssertEqual(ended.pids, [4242])
        XCTAssertEqual(client.sent.map(\.0), [LimitStops.message])
    }

    func testAChatWaitingForAPersonIsNotSentAnything() throws {
        let box = try Sandbox()
        boxes.append(box)
        let client = FakeClient()
        client.state = "blocked"
        let session = orcaSession()
        let chats = OrcaChats(env: box.env, client: client, sessions: { [session] }, end: { _ in XCTFail("not ended"); return true })
        XCTAssertEqual(chats.resume(stop(Profile.defaultID), target: Profile.builtInDefault(), profiles: [Profile.builtInDefault()]), .needsYou(OrcaChats.waitingWhat))
        XCTAssertTrue(client.sent.isEmpty)
    }

    func testAChatWithoutAProcessIsFoundFromWhatWasSeenBefore() throws {
        let box = try Sandbox()
        boxes.append(box)
        let client = FakeClient()
        let none = OrcaChats(env: box.env, client: client, sessions: { [] })
        XCTAssertEqual(none.resume(stop(Profile.defaultID), target: Profile.builtInDefault(), profiles: []), .notReachable)
        none.remember([orcaSession()])
        XCTAssertEqual(none.resume(stop(Profile.defaultID), target: Profile.builtInDefault(), profiles: []), .resumed)
        XCTAssertEqual(client.sent.map(\.1), [chatSession])
        // A terminal agent is never remembered or sent to.
        let box2 = try Sandbox()
        boxes.append(box2)
        let other = OrcaChats(env: box2.env, client: client, sessions: { [] })
        other.remember([orcaSession(structured: false)])
        XCTAssertTrue(other.remembered().filter { $0.key != "_order" }.isEmpty)
    }

    func testAMovedChatIsToldToResumeOnlyWhenItsWorkStopped() throws {
        let box = try Sandbox()
        boxes.append(box)
        let client = FakeClient()
        let chats = OrcaChats(env: box.env, client: client, sessions: { [] })
        let work = Profile(id: "work", displayName: "Work", configDir: "/w")
        let request = MoveRequest(session: orcaSession(), conversationId: conversation, cwd: "/Users/example/app", source: Profile.builtInDefault(), target: work)
        XCTAssertEqual(chats.continueMoved(request, resumeWork: false), .done)
        XCTAssertTrue(client.sent.isEmpty)
        XCTAssertEqual(chats.continueMoved(request, resumeWork: true), .resumed)
        XCTAssertEqual(client.sent.map(\.0), [ChatMover.movedMessage])
        client.listed = false
        guard case .workStopped = chats.continueMoved(request, resumeWork: true) else { return XCTFail() }
    }

    func testOrcaChatsAreResumableOnlyWithOrcaOn() throws {
        let box = try Sandbox()
        boxes.append(box)
        let line = #"{"type":"assistant","timestamp":"2026-12-14T10:00:00.000Z","cwd":"/Users/example/app","entrypoint":"orca","error":"rate_limit","isApiErrorMessage":true,"message":{"content":[{"type":"text","text":"You've hit your limit"}]}}"#
        try box.write(".claude/projects/-Users-example-app/\(conversation).jsonl", line + "\n")
        let now = Date()
        XCTAssertTrue(LimitStops(env: box.env).scan(profiles: [Profile.builtInDefault()], now: now).isEmpty)
        try OrcaSetupRecordStore(env: box.env).save(OrcaSetupRecord(
            profileId: "local-default", dataDir: "/x", shim: "/s", onAt: now, previousClaude: nil, hadAgentCmdOverrides: false,
            writtenClaude: "\"/s\"", previousSessionSearch: nil, writtenSessionSearch: "{}", addedSearchFolders: [],
            hadSearchFoldersFile: false, backup: nil))
        let stops = LimitStops(env: box.env).scan(profiles: [Profile.builtInDefault()], now: now)
        XCTAssertEqual(stops.map(\.conversationId), [conversation])
        XCTAssertEqual(stops.first?.entrypoint, "orca")
    }
}
