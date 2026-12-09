import Foundation
import XCTest

@testable import SpilloverCore

/// The JSON reports and settings commands desktop front ends use (`spillover state`,
/// `usage --json`, `doctor --json`, `profile logins|sharing --json`, `route which --json`,
/// `policy ...`).
final class FrontEndCommandsTests: XCTestCase {
    private func make(_ box: Sandbox, runner: FakeRunner = FakeRunner()) -> (FrontEndCommands, AppService) {
        let service = AppService(env: box.env, runner: runner)
        return (FrontEndCommands(service: service), service)
    }

    /// Encodes like the CLI and reads it back as plain JSON.
    private func json(_ value: some Encodable) throws -> Any {
        try JSONSerialization.jsonObject(with: FrontEndCommands.encode(value))
    }

    // MARK: Encoding

    func testEncodingSortsKeysAndWritesISODates() throws {
        struct Sample: Encodable { let b = 1; let a = Date(timeIntervalSince1970: 0) }
        let text = String(decoding: try FrontEndCommands.encode(Sample()), as: UTF8.self)
        XCTAssertTrue(text.contains("\"1970-01-01T00:00:00Z\""), text)
        let a = try XCTUnwrap(text.range(of: "\"a\"")), b = try XCTUnwrap(text.range(of: "\"b\""))
        XCTAssertLessThan(a.lowerBound, b.lowerBound)
    }

    // MARK: state

    func testStateListsAccountsFoldersAndSetup() throws {
        let box = try Sandbox()
        let (commands, service) = make(box)
        let work = try service.profiles.create(displayName: "Work")
        let folder = try box.mkdir("Code/api").path
        try service.assign(folder: folder, to: work.id)

        let state = try XCTUnwrap(json(commands.state()) as? [String: Any])
        XCTAssertEqual(state["schema"] as? Int, 1)
        XCTAssertEqual(state["home"] as? String, box.home.path)
        #if os(Linux)
        XCTAssertEqual(state["platform"] as? String, "linux")
        #else
        XCTAssertEqual(state["platform"] as? String, "macos")
        #endif

        let accounts = try XCTUnwrap(state["accounts"] as? [[String: Any]])
        XCTAssertEqual(accounts.map { $0["id"] as? String }, ["default", work.id])
        XCTAssertEqual(accounts[0]["isDefault"] as? Bool, true)
        XCTAssertNil(accounts[0]["configDir"], "Default has no config folder of its own")
        XCTAssertEqual(accounts[1]["configDir"] as? String, work.configDir)
        XCTAssertEqual(accounts[1]["folders"] as? [String], [folder])
        XCTAssertNil(accounts[1]["usage"], "no reading yet: the key is left out")

        let folders = try XCTUnwrap(state["folders"] as? [[String: Any]])
        let row = try XCTUnwrap(folders.first { $0["path"] as? String == folder })
        XCTAssertEqual(row["assigned"] as? Bool, true)
        let resolution = try XCTUnwrap(row["resolution"] as? [String: Any])
        XCTAssertEqual(resolution["kind"] as? String, "routed")
        XCTAssertEqual(resolution["profileId"] as? String, work.id)

        XCTAssertNotNil(state["setup"] as? [String: Any])
        XCTAssertNotNil(state["policy"] as? [String: Any])
        XCTAssertNil(state["routesProblem"])
    }

    func testStateReportsUnreadableRoutes() throws {
        let box = try Sandbox()
        let (commands, _) = make(box)
        let routes = box.env.paths.routesFile
        try FileManager.default.createDirectory(at: routes.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: routes)
        let state = try XCTUnwrap(json(commands.state()) as? [String: Any])
        XCTAssertNotNil(state["routesProblem"] as? String)
    }

    func testDemoSessionsAreChatsNotBackgroundHelpers() throws {
        // Demo homes sit in a temporary folder; their made-up chats must not count as helpers.
        let box = try Sandbox()
        let demoFile = box.root.appendingPathComponent("demo-sessions.json")
        var env = box.env
        env.processEnv["SPILLOVER_DEMO_SESSIONS"] = demoFile.path
        env.temporaryFolders = [box.root.path]
        let service = AppService(env: env, runner: FakeRunner())
        let work = try service.profiles.create(displayName: "Work")
        let folder = try box.mkdir("Code/api").path
        try service.assign(folder: folder, to: work.id)
        try Data(
            #"[{"pid": 4242, "folder": "Code/api", "account": "\#(work.id)", "editor": false, "minutesAgo": 5}]"#.utf8
        ).write(to: demoFile)

        let state = try XCTUnwrap(json(FrontEndCommands(service: service).state()) as? [String: Any])
        let sessions = try XCTUnwrap(state["sessions"] as? [[String: Any]])
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?["pid"] as? Int, 4242)
        XCTAssertEqual(sessions.first?["state"] as? String, "matches")
        XCTAssertEqual(sessions.first?["actualProfileId"] as? String, work.id)
    }

    // MARK: usage

    func testUsageClampsDaysAndFiltersByAccount() throws {
        let box = try Sandbox()
        let (commands, service) = make(box)
        let work = try service.profiles.create(displayName: "Work")

        let all = try commands.usage()
        XCTAssertEqual(all.map(\.profileId), ["default", work.id])
        XCTAssertEqual(all.first?.days, FrontEndCommands.defaultUsageDays)

        XCTAssertEqual(try commands.usage(days: 0).first?.days, 1)
        XCTAssertEqual(try commands.usage(days: 500).first?.days, 90)
        let one = try commands.usage(days: 7, profileId: work.id)
        XCTAssertEqual(one.map(\.profileId), [work.id])

        let row = try XCTUnwrap((json(one) as? [[String: Any]])?.first)
        XCTAssertEqual((row["byDay"] as? [Any])?.count, 7)
        XCTAssertEqual((row["week"] as? [Any])?.count, 7)
        XCTAssertNil(row["costUSD"], "no prices configured: no cost")
        let total = try XCTUnwrap(row["total"] as? [String: Any])
        XCTAssertEqual(total["messages"] as? Int, 0)
    }

    // MARK: Limits

    private let usageCache = """
        {"cachedUsageUtilization": {"fetchedAtMs": 1793000000000, "utilization": {
           "five_hour": {"utilization": 10, "resets_at": "2026-10-27T17:19:59+00:00"},
           "seven_day": {"utilization": 13, "resets_at": "2026-10-27T22:59:59+00:00"}}}}
        """

    func testRefreshLimitsChecksAccountsOneAtATimeAndSkipsThoseWithoutALogin() throws {
        let box = try Sandbox()
        let claude = try box.fakeExecutable("bin/claude")
        var env = box.env
        env.processEnv = ["PATH": claude.deletingLastPathComponent().path]
        let runner = FakeRunner()
        let service = AppService(env: env, runner: runner)
        let commands = FrontEndCommands(service: service)
        let work = try service.profiles.create(displayName: "Work")
        // A placeholder where the login would be: only its existence is checked.
        try box.write(
            String(CredentialFile.url(for: work, paths: env.paths).path.dropFirst(box.home.path.count + 1)), "placeholder")
        try box.write(".spillover/profiles/\(work.id)/.claude.json", usageCache)

        let rows = try commands.refreshLimits()
        XCTAssertEqual(rows.map(\.profileId), ["default", work.id])
        #if os(Linux)
        XCTAssertEqual(rows.first?.outcome, "noLogin")
        XCTAssertEqual(runner.calls.count, 1, "an account without a login is not checked")
        #endif
        XCTAssertEqual(rows.last?.outcome, "checked")
        XCTAssertEqual(rows.last?.capturedAt, Date(timeIntervalSince1970: 1_793_000_000))
        XCTAssertEqual(runner.calls.last?.env?["CLAUDE_CONFIG_DIR"], work.configDir)
        XCTAssertEqual(UsageStore(env: env).load(profileId: work.id)?.window(.sevenDay)?.usedPercentage, 13)

        let one = try commands.refreshLimits(profileId: work.id)
        XCTAssertEqual(one.map(\.profileId), [work.id])
        XCTAssertThrowsError(try commands.refreshLimits(profileId: "nope"))

        let row = try XCTUnwrap((json(one) as? [[String: Any]])?.first)
        XCTAssertEqual(Set(row.keys), ["profileId", "outcome", "capturedAt"])
    }

    func testFollowLimitsRecordsOnlyNewerReadingsAndRunsNothing() throws {
        let box = try Sandbox()
        let runner = FakeRunner()
        let (commands, _) = make(box, runner: runner)
        XCTAssertEqual(try commands.followLimits(), [])
        try box.write(".claude.json", usageCache)
        XCTAssertEqual(try commands.followLimits(), ["default"])
        XCTAssertEqual(try commands.followLimits(), [], "the same reading is not new twice")
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testUsageDaysMustBeANumber() throws {
        XCTAssertNil(try FrontEndCommands.days(nil))
        XCTAssertEqual(try FrontEndCommands.days("30"), 30)
        XCTAssertThrowsError(try FrontEndCommands.days("week")) { error in
            XCTAssertTrue(error is FrontEndCommands.UsageError)
        }
    }

    // MARK: health

    func testHealthRowsUseTheDocumentedStatuses() throws {
        let box = try Sandbox()
        let (commands, _) = make(box)
        let rows = commands.health(includeKeychain: false)
        XCTAssertFalse(rows.isEmpty)
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "ids are unique")
        for row in rows {
            XCTAssertTrue(["ok", "warning", "failure", "info"].contains(row.status), row.status)
            XCTAssertFalse(row.title.isEmpty)
        }
    }

    // MARK: logins

    private func claudeBox() throws -> (Sandbox, SBEnvironment) {
        let box = try Sandbox()
        let claude = try box.fakeExecutable("bin/claude")
        var env = box.env
        env.processEnv = ["PATH": claude.deletingLastPathComponent().path]
        return (box, env)
    }

    func testLoginsMaskEmailsAndReportEachState() throws {
        let (box, env) = try claudeBox()
        defer { withExtendedLifetime(box) {} }
        let runner = FakeRunner()
        let service = AppService(env: env, runner: runner)
        let work = try service.profiles.create(displayName: "Work")
        let commands = FrontEndCommands(service: service)

        runner.handler = { _, _ in
            CommandResult(
                status: 0,
                stdout: #"{"loggedIn": true, "email": "person@example.com", "orgName": "Example Org", "subscriptionType": "max"}"#)
        }
        let all = try commands.logins()
        XCTAssertEqual(all.map(\.profileId), ["default", work.id], "account order is kept")
        XCTAssertEqual(runner.calls.count, 2)
        XCTAssertTrue(runner.calls.allSatisfy { $0.args == ["auth", "status"] })
        let row = all[0]
        XCTAssertEqual(row.state, "loggedIn")
        XCTAssertEqual(row.plan, "Max")
        XCTAssertEqual(row.org, "Example Org")
        let email = try XCTUnwrap(row.email)
        XCTAssertFalse(email.contains("person@"), "emails are masked: \(email)")
        XCTAssertNil(row.error)

        runner.handler = { _, _ in CommandResult(status: 0, stdout: #"{"loggedIn": false}"#) }
        let out = try XCTUnwrap(commands.logins(profileId: work.id).first)
        XCTAssertEqual(out.state, "loggedOut")
        XCTAssertNil(out.email)
        XCTAssertEqual(runner.calls.last?.env?[ProfileEnvironment.configDirKey], work.configDir)

        runner.handler = { _, _ in CommandResult(status: 1, stdout: "", stderr: "boom") }
        let failed = try XCTUnwrap(commands.logins(profileId: work.id).first)
        XCTAssertEqual(failed.state, "error")
        XCTAssertNotNil(failed.error)
    }

    func testLoginsForOneAccount() throws {
        let (box, env) = try claudeBox()
        defer { withExtendedLifetime(box) {} }
        let runner = FakeRunner()
        runner.handler = { _, _ in CommandResult(status: 0, stdout: #"{"loggedIn": false}"#) }
        let service = AppService(env: env, runner: runner)
        let work = try service.profiles.create(displayName: "Work")
        let commands = FrontEndCommands(service: service)

        XCTAssertEqual(try commands.logins(profileId: work.id).map(\.profileId), [work.id])
        XCTAssertEqual(runner.calls.count, 1)
        XCTAssertThrowsError(try commands.logins(profileId: "nope")) { error in
            XCTAssertEqual(error as? ProfileError, .notFound("nope"))
        }
    }

    // MARK: sharing

    func testSharingListsEveryItemWithItsState() throws {
        let box = try Sandbox()
        let (commands, service) = make(box)
        let work = try service.profiles.create(displayName: "Work")
        try box.write(".claude/CLAUDE.md", "notes")
        try ProfileSharing(env: box.env).share("CLAUDE.md", from: .builtInDefault(), to: work)

        let rows = try commands.sharing(profileId: work.id)
        XCTAssertEqual(rows.map(\.item), ProfileSharing.shareable)
        let md = try XCTUnwrap(rows.first { $0.item == "CLAUDE.md" })
        XCTAssertEqual(md.state, "linked")
        XCTAssertTrue(md.available)
        XCTAssertTrue(md.suggested)
        let settings = try XCTUnwrap(rows.first { $0.item == "settings.json" })
        XCTAssertEqual(settings.state, "absent")
        XCTAssertFalse(settings.available, "not present in the normal setup")
        XCTAssertFalse(settings.suggested, "settings stay per account by default")
    }

    func testSharingArgumentErrors() throws {
        let box = try Sandbox()
        let (commands, _) = make(box)
        XCTAssertThrowsError(try commands.sharing(profileId: nil)) { error in
            XCTAssertTrue(error is FrontEndCommands.UsageError)
        }
        XCTAssertThrowsError(try commands.sharing(profileId: "nope")) { error in
            XCTAssertEqual(error as? ProfileError, .notFound("nope"))
        }
    }

    // MARK: route which

    func testWhichResolvesAssignedAndUnassignedFolders() throws {
        let box = try Sandbox()
        let (commands, service) = make(box)
        let work = try service.profiles.create(displayName: "Work")
        let root = try box.mkdir("Code/api").path
        let inside = try box.mkdir("Code/api/src").path
        try service.assign(folder: root, to: work.id)

        let routed = try XCTUnwrap(json(commands.which(folder: inside)) as? [String: Any])
        XCTAssertEqual(routed["folder"] as? String, inside)
        let r = try XCTUnwrap(routed["resolution"] as? [String: Any])
        XCTAssertEqual(r["kind"] as? String, "routed")
        XCTAssertEqual(r["profileId"] as? String, work.id)
        XCTAssertEqual(r["via"] as? String, root)

        let other = try box.mkdir("Elsewhere").path
        let unrouted = try XCTUnwrap((json(commands.which(folder: other)) as? [String: Any])?["resolution"] as? [String: Any])
        XCTAssertEqual(unrouted["kind"] as? String, "unrouted")
        XCTAssertNil(unrouted["profileId"])
    }

    // MARK: policy

    func testPolicyChangesAreSaved() throws {
        let box = try Sandbox()
        let (commands, service) = make(box)
        let work = try service.profiles.create(displayName: "Work")
        let personal = try service.profiles.create(displayName: "Personal")
        let store = AutoPolicyStore(env: box.env)

        try commands.policy(["unassigned", "auto"])
        XCTAssertEqual(store.current().unassigned, Profile.autoID)
        try commands.policy(["unassigned", work.id])
        XCTAssertEqual(store.current().unassigned, work.id)
        try commands.policy(["unassigned", "default"])
        XCTAssertNil(store.current().unassigned)

        try commands.policy(["threshold", "80"])
        XCTAssertEqual(store.current().threshold, 80)
        try commands.policy(["order", "\(personal.id),\(work.id)"])
        XCTAssertEqual(store.current().order, [personal.id, work.id])
        try commands.policy(["move-chats", "off"])
        XCTAssertFalse(store.current().moveOpenChats)
        try commands.policy(["resume-chats", "on"])
        XCTAssertTrue(store.current().resumeChats)

        try commands.policy(["cap", work.id, "week", "70%"])
        try commands.policy(["cap", work.id, "session", "90"])
        XCTAssertEqual(store.current().caps[work.id]?.sevenDay, 70)
        XCTAssertEqual(store.current().caps[work.id]?.fiveHour, 90)
        try commands.policy(["cap", work.id, "week", "none"])
        try commands.policy(["cap", work.id, "session", "none"])
        XCTAssertNil(store.current().caps[work.id], "an empty cap is removed")
    }

    func testPolicyShowChangesNothing() throws {
        let box = try Sandbox()
        let (commands, _) = make(box)
        let shown = try commands.policy([])
        XCTAssertEqual(shown, AutoPolicyStore(env: box.env).current())
        XCTAssertEqual(try commands.policy(["show"]), shown)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: box.env.paths.autoPolicyFile.path),
            "show does not write a policy file")
    }

    func testPolicyArgumentErrorsLeaveThePolicyAlone() throws {
        let box = try Sandbox()
        let (commands, service) = make(box)
        let work = try service.profiles.create(displayName: "Work")
        let store = AutoPolicyStore(env: box.env)
        let before = store.current()

        let usageErrors: [[String]] = [
            ["unassigned"],
            ["threshold"], ["threshold", "49"], ["threshold", "101"], ["threshold", "high"],
            ["order"], ["order", ""],
            ["move-chats"], ["move-chats", "maybe"], ["resume-chats", "2"],
            ["cap"], ["cap", work.id, "week"], ["cap", work.id, "month", "50"],
            ["cap", work.id, "week", "0"], ["cap", work.id, "week", "150"], ["cap", work.id, "week", "lots"],
            ["frobnicate"],
        ]
        for args in usageErrors {
            XCTAssertThrowsError(try commands.policy(args), "\(args)") { error in
                XCTAssertTrue(error is FrontEndCommands.UsageError, "\(args): \(error)")
            }
        }
        let unknownAccount: [[String]] = [
            ["unassigned", "nope"], ["order", "\(work.id),nope"], ["cap", "nope", "week", "50"],
        ]
        for args in unknownAccount {
            XCTAssertThrowsError(try commands.policy(args), "\(args)") { error in
                XCTAssertEqual(error as? ProfileError, .notFound("nope"), "\(args)")
            }
        }
        XCTAssertEqual(store.current(), before)
    }
}
