import Foundation
import XCTest

@testable import SpilloverCore

/// The shared limits refresh in a throwaway HOME: stand-in accounts, a `claude` that is
/// /usr/bin/true on a sandboxed PATH, and a recording runner, so no real Claude is asked.
final class LimitsRefreshTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeEnv(_ box: Sandbox) throws -> SBEnvironment {
        let bin = box.root.appendingPathComponent("fakebin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: bin.appendingPathComponent("claude").path, withDestinationPath: "/usr/bin/true")
        var env = box.env
        env.processEnv = ["PATH": bin.path]
        return env
    }

    private func profiles(_ env: SBEnvironment, _ names: [String]) throws -> [Profile] {
        try names.map { try ProfileStore(env: env).create(displayName: $0) }
    }

    private func record(_ env: SBEnvironment, by: LimitsRefresh.Source, secondsAgo: TimeInterval) throws {
        let record = LimitsRefresh.Record(at: now.addingTimeInterval(-secondsAgo), by: by, accounts: [:])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try SafeFS.ensureDir(env.paths.usageDir)
        try encoder.encode(record).write(to: LimitsRefresh(env: env).recordFile)
    }

    // MARK: Cadence

    func testCadenceIsTheAppsCheckInterval() {
        // Both apps check every sixth tick of 30 seconds.
        XCTAssertEqual(LimitsRefresh.cadence, 6 * 30)
        XCTAssertEqual(UsageTimer.defaultInterval, 3)
    }

    func testDueOnlyAfterTheCadenceAndLaterStillWhenAnAppRefreshed() {
        func last(_ by: LimitsRefresh.Source, _ ago: TimeInterval) -> LimitsRefresh.Record {
            .init(at: now.addingTimeInterval(-ago), by: by, accounts: [:])
        }
        XCTAssertTrue(LimitsRefresh.isDue(last: nil, now: now))
        XCTAssertFalse(LimitsRefresh.isDue(last: last(.background, 100), now: now))
        XCTAssertTrue(LimitsRefresh.isDue(last: last(.background, 170), now: now))
        XCTAssertFalse(LimitsRefresh.isDue(last: last(.command, 30), now: now))
        // An app that refreshed 3 to 4 minutes ago is about to check again: the fallback waits.
        XCTAssertFalse(LimitsRefresh.isDue(last: last(.linuxApp, 200), now: now))
        XCTAssertFalse(LimitsRefresh.isDue(last: last(.macApp, 239), now: now))
        XCTAssertTrue(LimitsRefresh.isDue(last: last(.linuxApp, 241), now: now))
        // Two days stale (the app was closed): due.
        XCTAssertTrue(LimitsRefresh.isDue(last: last(.linuxApp, 2 * 86400), now: now))
    }

    // MARK: Skipping

    func testSkipsWhenTheAppRefreshedRecently() throws {
        let box = try Sandbox()
        let env = try makeEnv(box)
        let accounts = try profiles(env, ["work", "home"])
        try record(env, by: .linuxApp, secondsAgo: 60)
        let runner = FakeRunner()
        let refresh = LimitsRefresh(env: env, runner: runner, hasLogin: { _ in true })

        let result = refresh.run(accounts, by: .background, ifDue: true, now: { self.now })
        guard case .skipped(let last) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(last.by, .linuxApp)
        XCTAssertTrue(runner.calls.isEmpty, "nothing may run when the app refreshed a minute ago")
        XCTAssertEqual(LimitsRefresh.logLine(result, now: now), "Limits were refreshed 1 min ago by the Spillover app; skipped.")
    }

    func testRefreshesWhenDueAndRecordsTheTimeAndTheRefresher() throws {
        let box = try Sandbox()
        let env = try makeEnv(box)
        let accounts = try profiles(env, ["work", "home"])
        try record(env, by: .linuxApp, secondsAgo: 2 * 86400)
        let runner = FakeRunner()
        let refresh = LimitsRefresh(env: env, runner: runner, hasLogin: { _ in true })

        guard case .refreshed(let rec) = refresh.run(accounts, by: .background, ifDue: true, now: { self.now }) else {
            return XCTFail("a two-day-old refresh is due")
        }
        XCTAssertEqual(runner.calls.count, 2)
        XCTAssertTrue(runner.calls.allSatisfy { $0.args.prefix(2) == ["-p", "/usage"] })
        XCTAssertEqual(rec.by, .background)
        XCTAssertEqual(refresh.last()?.at, now)
        XCTAssertEqual(refresh.last()?.by, .background)
        // Owner-only: it names accounts.
        let mode = try FileManager.default.attributesOfItem(atPath: refresh.recordFile.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.uint16Value, 0o600)

        // The next timer run, three minutes later less a little, finds it recent.
        let again = FakeRunner()
        let next = LimitsRefresh(env: env, runner: again, hasLogin: { _ in true })
            .run(accounts, by: .background, ifDue: true, now: { self.now.addingTimeInterval(100) })
        guard case .skipped = next else { return XCTFail("\(next)") }
        XCTAssertTrue(again.calls.isEmpty)
    }

    // MARK: Lock

    func testASecondRefresherNeverRunsWhileOneHoldsTheLock() throws {
        let box = try Sandbox()
        let env = try makeEnv(box)
        let accounts = try profiles(env, ["work"])
        let runner = FakeRunner()
        let refresh = LimitsRefresh(env: env, runner: runner, hasLogin: { _ in true })
        let held = try XCTUnwrap(try SafeFS.holdLock(refresh.lockFile))
        defer { held.release() }

        XCTAssertEqual(refresh.run(accounts, by: .background, ifDue: false, now: { self.now }), .busy)
        XCTAssertNil(refresh.refreshOne(accounts[0], by: .linuxApp, now: { self.now }))
        XCTAssertTrue(runner.calls.isEmpty)
        XCTAssertNil(refresh.last(), "a busy refresher records nothing")
    }

    func testTheLockIsCheckedAgainAfterItIsTaken() throws {
        // A refresher that waited for the lock finds the one before it just finished.
        let box = try Sandbox()
        let env = try makeEnv(box)
        let accounts = try profiles(env, ["work"])
        try record(env, by: .background, secondsAgo: 86400)
        let runner = FakeRunner()
        var calls = 0
        let refresh = LimitsRefresh(env: env, runner: runner, hasLogin: { _ in true })
        let result = refresh.run(accounts, by: .background, ifDue: true, now: {
            calls += 1
            // Right after the first look (the record was read, found old), an app refreshed.
            if calls == 1 { try? self.record(env, by: .linuxApp, secondsAgo: 0) }
            return self.now
        })
        guard case .skipped = result else { return XCTFail("\(result)") }
        XCTAssertTrue(runner.calls.isEmpty)
    }

    // MARK: Failures

    func testOneFailingAccountDoesNotStopTheOthers() throws {
        let box = try Sandbox()
        let env = try makeEnv(box)
        let accounts = try profiles(env, ["gone", "busy", "fine", "nologin"])
        let runner = FakeRunner()
        var n = 0
        runner.handler = { _, _ in
            n += 1
            switch n {
            case 1: return CommandResult(status: 1, stderr: "Error: Not logged in. Please run /login")
            case 2: return CommandResult(status: 1, stderr: "API Error: 429 rate_limit_error")
            default: return CommandResult(status: 0, stdout: #"{"type":"result","is_error":false}"#)
            }
        }
        try box.write(".spillover/profiles/fine/.claude.json", Self.cache)
        let refresh = LimitsRefresh(env: env, runner: runner, hasLogin: { $0.id != "nologin" })

        guard case .refreshed(let rec) = refresh.run(accounts, by: .background, ifDue: false, now: { self.now }) else {
            return XCTFail("expected a refresh")
        }
        XCTAssertEqual(rec.accounts["gone"]?.outcome, .signedOut)
        XCTAssertEqual(rec.accounts["busy"]?.outcome, .rateLimited)
        XCTAssertEqual(rec.accounts["fine"]?.outcome, .refreshed)
        XCTAssertEqual(rec.accounts["nologin"]?.outcome, .signedOut)
        XCTAssertEqual(runner.calls.count, 3, "an account without a login runs nothing")
        XCTAssertEqual(UsageStore(env: env).load(profileId: "fine")?.window(.fiveHour)?.usedPercentage, 10)
        XCTAssertEqual(
            LimitsRefresh.summary(rec, names: ["gone": "Gone", "busy": "Busy", "nologin": "No login"], now: now),
            "just now by the background refresher; rate limited: Busy; signed out: Gone, No login")
    }

    func testTheLogLineNamesNoAccountAndCarriesNoClaudeOutput() throws {
        let box = try Sandbox()
        let env = try makeEnv(box)
        let accounts = try profiles(env, ["someone@example.com", "work"])
        let runner = FakeRunner()
        runner.handler = { _, _ in CommandResult(status: 1, stderr: "token sk-ant-oat01-SECRET for someone@example.com expired; please log in") }
        let result = LimitsRefresh(env: env, runner: runner, hasLogin: { _ in true })
            .run(accounts, by: .background, ifDue: false, now: { self.now })
        let line = LimitsRefresh.logLine(result, now: now)
        XCTAssertEqual(line, "Refreshed limits for 2 account(s): 2 signed out.")
        for secret in ["someone", "example.com", "sk-ant", "SECRET", "work"] { XCTAssertFalse(line.contains(secret), secret) }
        let saved = String(decoding: try Data(contentsOf: LimitsRefresh(env: env).recordFile), as: UTF8.self)
        for secret in ["sk-ant", "SECRET", "expired"] { XCTAssertFalse(saved.contains(secret), secret) }
    }

    func testClassifiesHowACheckEnded() {
        typealias F = AccountUsageFetcher
        XCTAssertEqual(F.classify(CommandResult(status: 0, stdout: #"{"is_error":false,"result":"rate limits reset at 5pm"}"#)), .refreshed)
        XCTAssertEqual(F.classify(CommandResult(status: 0, stdout: #"{"is_error":true,"result":"OAuth token has expired"}"#)), .signedOut)
        XCTAssertEqual(F.classify(CommandResult(status: 1, stderr: "Too Many Requests")), .rateLimited)
        XCTAssertEqual(F.classify(CommandResult(status: 1, stderr: "Invalid API key")), .signedOut)
        XCTAssertEqual(F.classify(CommandResult(status: 1, stderr: "used 4290 tokens; segfault")), .failed)
        XCTAssertEqual(F.classify(CommandResult(status: 0, timedOut: true)), .failed)
    }

    // MARK: Showing it

    func testOneAccountAtATimeIsRecordedAsTheAppsRefresh() throws {
        let box = try Sandbox()
        let env = try makeEnv(box)
        let accounts = try profiles(env, ["work"])
        // The background refresher ran yesterday; now the app checks an account.
        try record(env, by: .background, secondsAgo: 86400)
        let refresh = LimitsRefresh(env: env, runner: FakeRunner(), hasLogin: { _ in true })
        try box.write(".spillover/profiles/work/.claude.json", Self.cache)
        XCTAssertEqual(refresh.refreshOne(accounts[0], by: .linuxApp, now: { self.now }), .refreshed)
        XCTAssertEqual(refresh.last()?.by, .linuxApp)
        XCTAssertEqual(refresh.last()?.at, now)
        // And then the fallback leaves it alone.
        let runner = FakeRunner()
        let result = LimitsRefresh(env: env, runner: runner, hasLogin: { _ in true })
            .run(accounts, by: .background, ifDue: true, now: { self.now.addingTimeInterval(180) })
        guard case .skipped = result else { return XCTFail("\(result)") }
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testStateReportShowsTheLastRefresh() throws {
        let box = try Sandbox()
        let env = try makeEnv(box)
        XCTAssertNil(StateReport.setup(env: env).limitsRefresh)
        _ = try profiles(env, ["work"])
        _ = LimitsRefresh(env: env, runner: FakeRunner(), hasLogin: { _ in false })
            .run(try ProfileStore(env: env).all().filter { $0.id == "work" }, by: .background, ifDue: false, now: { self.now })
        let shown = try XCTUnwrap(StateReport.setup(env: env).limitsRefresh)
        XCTAssertEqual(shown.by, "background")
        XCTAssertEqual(shown.at, now)
        XCTAssertEqual(shown.problems, ["work": "signed-out"])
    }

    static let cache = """
        {"oauthAccount": {"emailAddress": "someone@example.com"},
         "cachedUsageUtilization": {"fetchedAtMs": 1793000000000, "utilization": {
           "five_hour": {"utilization": 10, "resets_at": "2026-10-21T15:00:00Z"},
           "seven_day": {"utilization": 13, "resets_at": "2026-10-27T22:59:59Z"}}}}
        """
}
