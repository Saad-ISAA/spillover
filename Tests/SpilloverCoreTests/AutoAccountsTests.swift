import Foundation
import XCTest

@testable import SpilloverCore

/// Auto limited to chosen accounts, per folder. Temporary homes and stand-in accounts only (a
/// made-up login, a placeholder login file that is never read, a limit reading).
final class AutoAccountsTests: XCTestCase {
    private let now = Date()
    private let chat = "1b671a64-40d5-491e-99b0-da01ff1f3341"

    private struct Home {
        let box: Sandbox
        let env: SBEnvironment
        let service: AppService
        /// Two accounts of one organization, and a personal one outside it.
        let orgA: Profile, orgB: Profile, third: Profile
        let folder: String
    }

    private func setup(processEnv: [String: String] = [:]) throws -> Home {
        let box = try Sandbox(processEnv: processEnv)
        var env = box.env
        env.temporaryFolders = []
        let a = try account("Org A", organization: true, env), b = try account("Org B", organization: true, env)
        let c = try account("Third", organization: false, env)
        return Home(box: box, env: env, service: AppService(env: env), orgA: a, orgB: b, third: c, folder: try box.mkdir("bots/one").path)
    }

    private func account(_ name: String, organization: Bool, _ env: SBEnvironment) throws -> Profile {
        let p = try ProfileStore(env: env).create(displayName: name)
        let type = organization ? "claude_team" : "claude_max"
        try Data(#"{"oauthAccount":{"accountUuid":"u-\#(p.id)","organizationUuid":"o","organizationType":"\#(type)"}}"#.utf8)
            .write(to: ClaudeAccountState(env: env).stateFile(for: p))
        try Data("placeholder".utf8).write(to: CredentialFile.url(for: p, paths: env.paths))
        return p
    }

    private func use(_ p: Profile, _ percent: Double, resetsIn: TimeInterval = 2 * 3600, _ h: Home) throws {
        try UsageStore(env: h.env).save(UsageSnapshot(
            profileId: p.id, capturedAt: now,
            windows: [UsageWindow(kind: .fiveHour, usedPercentage: percent, resetsAt: now.addingTimeInterval(resetsIn))]))
    }

    private func limit(_ h: Home, _ accounts: [Profile]) throws {
        try h.service.assign(folder: h.folder, to: Profile.autoID, accounts: .only(accounts.map(\.id)))
    }

    private func allowMoves(_ h: Home, _ accounts: [Profile]) throws {
        var policy = AutoPolicyStore(env: h.env).current()
        policy.organizationMoves = accounts.map(\.id)
        try AutoPolicyStore(env: h.env).save(policy)
    }

    private func pick(_ h: Home, holder: Profile? = nil) -> String? {
        if case .routed(let p, _) = Resolver(env: h.env).resolve(cwd: h.folder, preferring: holder?.id, record: false) { return p.id }
        return nil
    }

    private func refusal(_ h: Home, holder: Profile? = nil) -> Refusal? {
        if case .refused(let r) = Resolver(env: h.env).resolve(cwd: h.folder, preferring: holder?.id, record: false) { return r }
        return nil
    }

    private func hold(_ p: Profile, _ h: Home, _ text: String = #"{"type":"assistant","message":{"stop_reason":"end_turn","content":[]}}"#) throws {
        let dir = URL(fileURLWithPath: try XCTUnwrap(p.configDir))
            .appendingPathComponent("projects/\(ConversationStore.projectKey(cwd: h.folder))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data((text + "\n").utf8).write(to: dir.appendingPathComponent("\(chat).jsonl"))
    }

    private func session(on p: Profile, _ h: Home) -> RunningSession {
        let ext = Editor.code.claudeSessionURL(chat)?.host ?? ""
        return RunningSession(
            pid: 999_999, executable: "/x/.vscode/extensions/\(ext)-2.1.310-linux-x64/resources/native-binary/claude",
            cwd: h.folder, configDir: p.configDir, spilloverProfile: p.id, startedAt: now, conversationId: chat)
    }

    // MARK: Storage

    func testAFileWithoutAChoiceMeansEveryAccountAndIsWrittenBackTheSame() throws {
        let h = try setup()
        try h.box.write(".spillover/routes.json", #"{"version":1,"routes":[{"folder":"\#(h.folder)","profileId":"auto","createdAt":"2026-01-01T00:00:00Z"}]}"#, mode: 0o600)
        XCTAssertNil(try h.service.routes.routes().first?.accounts)
        XCTAssertNil(Resolver(env: h.env).autoAccounts(cwd: h.folder))
        // Limiting another folder leaves this one's entry without the key.
        let other = try h.box.mkdir("bots/two").path
        try h.service.assign(folder: other, to: Profile.autoID, accounts: .only([h.orgA.id]))
        let file = try JSONSerialization.jsonObject(with: Data(contentsOf: h.env.paths.routesFile)) as? [String: Any]
        let rows = try XCTUnwrap(file?["routes"] as? [[String: Any]])
        XCTAssertNil(try XCTUnwrap(rows.first { $0["folder"] as? String == h.folder })["accounts"])
        XCTAssertEqual(rows.first { $0["folder"] as? String == other }?["accounts"] as? [String], [h.orgA.id])
    }

    func testAtLeastOneKnownAccountIsNeededAndOnlyOnAuto() throws {
        let h = try setup()
        func fails(_ to: String, _ ids: [String], _ expected: RouteError) {
            XCTAssertThrowsError(try h.service.assign(folder: h.folder, to: to, accounts: .only(ids))) { XCTAssertEqual($0 as? RouteError, expected) }
        }
        fails("auto", [], .noAccountsChosen)
        fails("auto", ["nobody"], .unknownProfile("nobody"))
        fails("auto", ["auto"], .unknownProfile("auto"))
        fails(h.orgA.id, [h.orgA.id], .accountsNeedAuto)
        XCTAssertTrue(try h.service.routes.routes().isEmpty)
        let commands = FrontEndCommands(service: h.service)
        func parsed(_ words: String...) throws -> AutoAccountsChange { try commands.routeSet(["/f", "auto"] + words).accounts }
        XCTAssertEqual(try parsed(), .keep)
        XCTAssertEqual(try parsed("--accounts", "all"), .all)
        XCTAssertEqual(try parsed("--accounts=*"), .all)
        XCTAssertEqual(try parsed("--accounts", " a, b ,"), .only(["a", "b"]))
    }

    func testAutoAgainKeepsTheChoiceAndAllClearsIt() throws {
        let h = try setup()
        try limit(h, [h.orgA, h.orgB])
        try h.service.assign(folder: h.folder, to: Profile.autoID)
        XCTAssertEqual(try h.service.routes.routes().first?.accounts, [h.orgA.id, h.orgB.id])
        try h.service.assign(folder: h.folder, to: Profile.autoID, accounts: .all)
        XCTAssertNil(try h.service.routes.routes().first?.accounts)
    }

    func testGoingToOneAccountAndBackToAutoDoesNotWidenTheFolder() throws {
        let h = try setup()
        try limit(h, [h.orgA, h.orgB])
        try h.service.assign(folder: h.folder, to: h.third.id)
        let fixed = try XCTUnwrap(h.service.routes.route(on: h.folder))
        XCTAssertEqual(fixed.profileId, h.third.id)
        XCTAssertNil(fixed.autoAccounts, "no limit applies to a folder on one account")
        XCTAssertEqual(pick(h), h.third.id)
        // The apps read the kept choice, to tick it again.
        let row = try XCTUnwrap(FrontEndCommands(service: h.service).state(now: now).folders.first { $0.path == h.folder })
        XCTAssertNil(row.autoAccounts)
        XCTAssertEqual(row.chosenAccounts, [h.orgA.id, h.orgB.id])

        try h.service.assign(folder: h.folder, to: Profile.autoID)
        XCTAssertEqual(try h.service.routes.route(on: h.folder)?.autoAccounts, [h.orgA.id, h.orgB.id])
        try use(h.orgA, 95, h)
        try use(h.orgB, 90, h)
        XCTAssertNotEqual(pick(h), h.third.id)
    }

    func testTheCommandLineSaysHowToHaveALostChoiceBack() throws {
        let h = try setup()
        let commands = FrontEndCommands(service: h.service)
        let set = "spillover route set \"\(h.folder)\" auto"
        let exact = "\(set) --accounts '\(h.orgA.id)','\(h.orgB.id)'"
        func back(_ change: () throws -> Void) throws -> String? {
            let route = try h.service.routes.route(on: h.folder), choice = try h.service.routes.choice(on: h.folder)
            try change()
            return try commands.wayBack(on: h.folder, route: route, choice: choice)
        }
        func assign(_ id: String, _ accounts: AutoAccountsChange = .keep) throws { try h.service.assign(folder: h.folder, to: id, accounts: accounts) }

        try limit(h, [h.orgA, h.orgB])
        XCTAssertNil(try back { try assign(Profile.autoID) }, "nothing was lost")
        XCTAssertEqual(try back { try assign(Profile.autoID, .all) }?.hasSuffix(exact), true)
        try limit(h, [h.orgA, h.orgB])
        // On one account, or none, the choice stays, so plain auto is enough.
        XCTAssertEqual(try back { try assign(h.third.id) }?.hasSuffix(set), true)
        XCTAssertNil(try back { try h.service.unassign(folder: h.folder) }, "it was not limited just before")
        try assign(Profile.autoID)
        XCTAssertEqual(try h.service.routes.route(on: h.folder)?.autoAccounts, [h.orgA.id, h.orgB.id])
        XCTAssertEqual(try back { try h.service.unassign(folder: h.folder) }?.hasSuffix(set), true)
        try limit(h, [h.orgA, h.orgB])
        try assign(h.third.id)
        XCTAssertEqual(try back { try assign(Profile.autoID, .all) }?.hasSuffix(exact), true)
        // An account removed since can't be named.
        try limit(h, [h.orgA, h.orgB])
        try h.service.removeProfile(id: h.orgA.id, unassign: false, deleteDirectory: false)
        XCTAssertEqual(try back { try assign(Profile.autoID, .all) }?.hasSuffix("--accounts '\(h.orgB.id)'"), true)
        XCTAssertNil(try back { try assign(h.third.id) }, "no choice, nothing to say")
    }

    func testAnEmptyListInTheFileIsNotEveryAccount() throws {
        let h = try setup()
        try h.box.write(".spillover/routes.json", #"{"version":1,"routes":[{"folder":"\#(h.folder)","profileId":"auto","accounts":[],"createdAt":"2026-01-01T00:00:00Z"}]}"#, mode: 0o600)
        XCTAssertEqual(refusal(h)?.code, .noChosenAccounts)
    }

    // MARK: Picking

    func testNewChatsUseOnlyChosenAccountsEvenWhenAllAreFull() throws {
        let h = try setup()
        try limit(h, [h.orgA, h.orgB])
        try use(h.orgA, 60, h)
        try use(h.orgB, 40, h)
        try use(h.third, 0, h)
        XCTAssertEqual(pick(h), h.orgB.id, "the most room among the chosen ones")
        try use(h.orgB, 95, h)
        XCTAssertEqual(pick(h), h.orgA.id)
        try use(h.orgA, 99, resetsIn: 3600, h)
        XCTAssertEqual(pick(h), h.orgB.id, "all full: still a chosen one, though Third is empty")
        let report = try XCTUnwrap(Resolver(env: h.env).autoAccounts(cwd: h.folder, now: now))
        XCTAssertTrue(report.allFull)
        XCTAssertEqual(try XCTUnwrap(report.roomAt).timeIntervalSince(now), 3600, accuracy: 2, "the first of them to have room")
        XCTAssertTrue(report.notes.contains { $0.contains("continue when a chosen account has room") })
    }

    func testAKeptAccountOutsideTheChoiceIsDropped() throws {
        let h = try setup()
        try h.service.assign(folder: h.folder, to: h.third.id)
        try h.service.assign(folder: h.folder, to: Profile.autoID)
        XCTAssertEqual(AutoChoices(env: h.env).current(folder: h.folder), h.third.id)
        try limit(h, [h.orgA, h.orgB])
        XCTAssertNil(AutoChoices(env: h.env).current(folder: h.folder))
        // Left behind by something else: not used either.
        AutoChoices(env: h.env).record(folder: h.folder, profileId: h.third.id)
        XCTAssertEqual(pick(h), h.orgA.id)
        // One inside the choice stays.
        AutoChoices(env: h.env).record(folder: h.folder, profileId: h.orgB.id)
        try limit(h, [h.orgA, h.orgB])
        XCTAssertEqual(pick(h), h.orgB.id)
    }

    func testOrderCapsAndUnavailableApplyOnTop() throws {
        let h = try setup()
        try limit(h, [h.orgA, h.orgB])
        var policy = AutoPolicy(order: [h.third.id, h.orgB.id, h.orgA.id])
        try AutoPolicyStore(env: h.env).save(policy)
        XCTAssertEqual(pick(h), h.orgB.id, "the order breaks the tie")
        try use(h.orgB, 50, h)
        try use(h.orgA, 60, h)
        policy.caps = [h.orgB.id: AccountCap(fiveHour: 30)]
        try AutoPolicyStore(env: h.env).save(policy)
        XCTAssertEqual(pick(h), h.orgA.id, "at its cap")
        policy.caps = [:]
        policy.unavailable = [h.orgB.id]
        try AutoPolicyStore(env: h.env).save(policy)
        XCTAssertEqual(pick(h), h.orgA.id)
        // An account left out of the order stays unusable, and that is said.
        policy = AutoPolicy(order: [h.orgA.id])
        try AutoPolicyStore(env: h.env).save(policy)
        XCTAssertEqual(pick(h), h.orgA.id)
        let report = try XCTUnwrap(Resolver(env: h.env).autoAccounts(cwd: h.folder))
        XCTAssertEqual(report.accounts.map(\.problem), [nil, .notInOrder])
        policy.order = [h.third.id]
        try AutoPolicyStore(env: h.env).save(policy)
        XCTAssertEqual(refusal(h)?.code, .noChosenAccounts)
    }

    func testRemovedAndSignedOutAccountsAreIgnoredAndNeverWidenTheChoice() throws {
        let h = try setup()
        try limit(h, [h.orgA, h.orgB])
        try h.service.removeProfile(id: h.orgA.id, unassign: false, deleteDirectory: false)
        XCTAssertEqual(pick(h), h.orgB.id)
        var report = try XCTUnwrap(Resolver(env: h.env).autoAccounts(cwd: h.folder))
        XCTAssertEqual(report.accounts.first?.problem, .removed)
        XCTAssertTrue(report.notes.contains { $0.contains("was removed") })

        var policy = AutoPolicy()
        policy.unavailable = [h.orgB.id]
        try AutoPolicyStore(env: h.env).save(policy)
        report = try XCTUnwrap(Resolver(env: h.env).autoAccounts(cwd: h.folder))
        XCTAssertEqual(report.accounts.last?.problem, .signedOut)
        let r = try XCTUnwrap(refusal(h), "Third is signed in and empty, but it was not chosen")
        XCTAssertEqual(r.code, .noChosenAccounts)
        XCTAssertTrue(r.message.contains("Org B is signed out"))
        XCTAssertTrue(Doctor(env: h.env, keychain: nil).run().contains { $0.id == "auto-accounts:\(h.folder)" && $0.status == .failure })
    }

    #if os(Linux)
    func testAnAccountWithoutALoginFileIsSignedOut() throws {
        let h = try setup()
        try limit(h, [h.orgA, h.orgB])
        try FileManager.default.removeItem(at: CredentialFile.url(for: h.orgA, paths: h.env.paths))
        XCTAssertEqual(pick(h), h.orgB.id)
        XCTAssertEqual(Resolver(env: h.env).autoAccounts(cwd: h.folder)?.accounts.first?.problem, .signedOut)
    }
    #endif

    func testTheNearestFolderDecidesAndOthersAreUntouched() throws {
        let h = try setup()
        let parent = h.box.home.appendingPathComponent("bots").path
        try h.service.assign(folder: parent, to: Profile.autoID, accounts: .only([h.third.id]))
        XCTAssertEqual(pick(h), h.third.id, "inherited from the folder above")
        XCTAssertEqual(Resolver(env: h.env).autoAccounts(cwd: h.folder)?.folder, parent)
        try limit(h, [h.orgB])
        XCTAssertEqual(pick(h), h.orgB.id)
        try h.service.assign(folder: h.folder, to: Profile.autoID, accounts: .all)
        XCTAssertNil(Resolver(env: h.env).autoAccounts(cwd: h.folder), "every account here, whatever the folder above allows")
    }

    // MARK: A closed chat on an account outside the choice

    func testAChatThatMayNotMoveIntoAnyChosenAccountIsRefusedWithTheWayToContinueIt() throws {
        let h = try setup(processEnv: ["PATH": "/usr/bin:/bin", "SPILLOVER_REAL_CLAUDE": "/usr/bin/true"])
        try limit(h, [h.orgA, h.orgB])
        try hold(h.third, h)
        func launch(_ args: [String]) -> LaunchDecision {
            LaunchPlanner(env: h.env, runner: FakeRunner()).plan(LaunchRequest(mode: .shellShim, cwd: h.folder, args: args, environment: h.env.processEnv))
        }
        guard case .refuse(let text) = launch(["--resume", chat]) else { return XCTFail("expected a refusal") }
        XCTAssertTrue(text.contains("This chat is safe"))
        XCTAssertTrue(text.contains("still on Third"))
        XCTAssertTrue(text.contains("spillover policy org-moves '\(h.orgA.id)' on"))
        XCTAssertTrue(text.contains("--accounts '\(h.orgA.id)','\(h.orgB.id)','\(h.third.id)'"))
        XCTAssertTrue(ConversationStore(env: h.env).holders(id: chat, cwd: h.folder, among: [h.orgA, h.orgB]).isEmpty)
        // New chats start; choosing the accounts did not grant the permission.
        guard case .exec(let plan, _) = launch(["--output-format", "stream-json"]) else { return XCTFail("new chats start") }
        XCTAssertEqual(plan.environment[ProfileEnvironment.profileKey], h.orgA.id)
        XCTAssertTrue(AutoPolicyStore(env: h.env).current().organizationMoves.isEmpty)
        let report = try XCTUnwrap(Resolver(env: h.env).autoAccounts(cwd: h.folder))
        XCTAssertEqual(report.accounts.map(\.receivesMoves), [false, false])
        XCTAssertEqual(report.notes.filter { $0.contains("Auto cannot move chats into") }.count, 2)
        XCTAssertNil(report.openChatsNote(movesOpenChats: true), "nothing moves here")

        // The step it names works: the chat continues there with its history.
        _ = try FrontEndCommands(service: h.service).policy(["org-moves", h.orgA.id, "on"])
        guard case .exec(let moved, _) = launch(["--resume", chat]) else { return XCTFail("allowed now") }
        XCTAssertEqual(moved.environment[ProfileEnvironment.profileKey], h.orgA.id)
        XCTAssertTrue(Resolver(env: h.env).autoAccounts(cwd: h.folder)?.openChatsNote(movesOpenChats: true)?.contains("when they are idle") == true)
    }

    func testAChatOnAChosenAccountStaysThereWithoutThePermission() throws {
        let h = try setup()
        try limit(h, [h.orgA, h.orgB])
        try use(h.orgA, 100, h)
        XCTAssertEqual(pick(h, holder: h.orgA), h.orgA.id, "it waits for its own account")
        try allowMoves(h, [h.orgB])
        XCTAssertEqual(pick(h, holder: h.orgA), h.orgB.id)
    }

    // MARK: Open chats

    func testAnOpenChatOutsideTheChoiceMovesOnceAChosenAccountMayTakeItAndHasRoom() throws {
        let h = try setup()
        try use(h.third, 10, h)
        let open = session(on: h.third, h)
        func assessed() -> SessionAssessment { SessionScanner(env: h.env).assess([open])[0] }
        func candidates() -> Int {
            ChatMover.automaticCandidates(
                [assessed()], policy: AutoPolicyStore(env: h.env).current(), moves: [:], snapshots: h.service.usageSnapshots(), now: now,
                resolution: { h.service.resolve(folder: $0) }).count
        }
        func check() -> ChatMover.Check {
            ChatMover.check(
                assessed(), automatic: true, profiles: (try? h.service.allProfiles()) ?? [], demo: false, inProgress: false,
                editorConnected: { _ in true }, loggedOut: { _ in false }, targetFacts: {
                    var facts = ChatMover.TargetFacts.live($0, env: h.env)
                    facts.completedFirstRun = true
                    return facts
                })
        }
        try h.service.assign(folder: h.folder, to: h.third.id)
        try h.service.assign(folder: h.folder, to: Profile.autoID)
        XCTAssertEqual(assessed().state, .matches, "not limited: a chat stays while its account has room")

        try limit(h, [h.orgA, h.orgB])
        XCTAssertEqual(assessed().state, .stale(expected: h.orgA.id))
        XCTAssertEqual(check(), .skip, "no permission: never moved by itself")
        // Only Org B may take it, though the folder's new chats go to Org A.
        try allowMoves(h, [h.orgB])
        XCTAssertEqual(assessed().state, .stale(expected: h.orgB.id))
        guard case .start(let request) = check() else { return XCTFail("expected a move") }
        XCTAssertEqual(request.target.id, h.orgB.id)
        XCTAssertEqual(candidates(), 1)
        try use(h.orgA, 100, h)
        try use(h.orgB, 100, h)
        XCTAssertEqual(candidates(), 0, "nobody chosen has room yet")
        // Moving open chats is still a setting of its own.
        try use(h.orgB, 0, h)
        var policy = AutoPolicyStore(env: h.env).current()
        policy.moveOpenChats = false
        try AutoPolicyStore(env: h.env).save(policy)
        XCTAssertEqual(candidates(), 0)
    }

    func testAMisplacedChatIsNeverMovedInTheMiddleOfATurn() async throws {
        let h = try setup()
        try limit(h, [h.orgA])
        try allowMoves(h, [h.orgA])
        try hold(h.third, h, #"{"type":"assistant","message":{"stop_reason":"tool_use"}}"#)
        let request = MoveRequest(session: session(on: h.third, h), conversationId: chat, cwd: h.folder, source: h.third, target: h.orgA)
        do {
            _ = try await ChatMover(env: h.env).perform(
                request, automatic: true, profiles: try h.service.allProfiles(), stillBehind: { true }, stopsWork: { false }, switching: {},
                poll: 0.05, maxWait: 0.3, end: { _ in XCTFail("ended in the middle of a turn"); return true })
            XCTFail("expected it to wait")
        } catch { XCTAssertEqual(error as? MoveFailure, .stillBusy) }
    }

    // MARK: Chats stopped by a limit

    func testAStoppedChatWaitsForAChosenAccountAndARefusedOneSaysWhy() throws {
        let h = try setup()
        try limit(h, [h.orgA, h.orgB])
        try use(h.orgA, 100, h)
        try use(h.orgB, 100, resetsIn: 3600, h)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stop = #"{"type":"assistant","timestamp":"\#(f.string(from: now.addingTimeInterval(-600)))","cwd":"\#(h.folder)","entrypoint":"claude-vscode","isSidechain":false,"error":"rate_limit","isApiErrorMessage":true,"message":{"content":[{"type":"text","text":"You've hit your 5-hour limit"}]}}"#
        try hold(h.orgA, h, stop)
        func scan() throws -> (chats: [StoppedChat], due: [DueResume]) {
            ChatResumes(env: h.env).scan(profiles: try h.service.allProfiles(), snapshots: h.service.usageSnapshots(), caps: [:], record: false, now: now)
        }
        var found = try scan()
        XCTAssertEqual(found.chats.first?.targetProfileId, h.orgA.id, "Third is empty but was not chosen")
        XCTAssertTrue(found.due.isEmpty)
        XCTAssertNotNil(found.chats.first?.expected)

        // Stopped on an account outside the choice, with none it may move to.
        try FileManager.default.removeItem(atPath: try XCTUnwrap(h.orgA.configDir) + "/projects")
        try hold(h.third, h, stop)
        found = try scan()
        XCTAssertEqual(found.chats.count, 1)
        XCTAssertNil(found.chats.first?.targetProfileId)
        XCTAssertTrue(try XCTUnwrap(found.chats.first?.problem).contains("This chat is safe"))
        let report = try FrontEndCommands(service: h.service).prepareResume([chat])
        XCTAssertTrue(report.message.contains("This chat is safe"))
        // Allowed into Org B: it continues there once Org B has room, never elsewhere.
        try allowMoves(h, [h.orgB])
        XCTAssertEqual(try scan().chats.first?.targetProfileId, h.orgB.id)
    }

    // MARK: A tier on any account

    func testATierOnAnyAccountPicksOnlyAmongTheChosenOnes() throws {
        let h = try setup(processEnv: ["PATH": "/usr/bin:/bin", "SPILLOVER_REAL_CLAUDE": "/usr/bin/true"])
        let delegates = Delegates(env: h.env)
        try delegates.addProvider(name: "selfhosted", kind: .openai, baseURL: "http://127.0.0.1:9999/v1", models: ["day-a"])
        try delegates.setTier(.quick, models: ["day-a"], claude: .haiku)
        try delegates.setKey("selfhosted", key: "provider-secret")
        let runner = FakeRunner()
        runner.gateway(in: delegates.folder.path)
        runner.handler = { exe, _ in CommandResult(status: exe.hasSuffix("curl") ? 0 : 7) }
        try use(h.orgA, 60, h)
        try use(h.orgB, 40, h)
        try use(h.third, 0, h)
        for p in [h.orgA, h.orgB, h.third] { try Delegates.ClaudeAccounts(env: h.env).set(p.id, on: true) }
        try limit(h, [h.orgA, h.orgB])
        try FolderModels(env: h.env).set(folder: h.folder, to: .tier(.quick))
        try FolderModels(env: h.env).setAccounts(folder: h.folder, .any)
        func plan(_ args: [String] = ["--output-format", "stream-json"]) throws -> LaunchPlan {
            let decision = LaunchPlanner(env: h.env, runner: runner).plan(LaunchRequest(mode: .shellShim, cwd: h.folder, args: args, environment: h.env.processEnv))
            guard case .exec(let plan, _) = decision else { throw SafeFS.Failure(description: "refused: \(decision)") }
            return plan
        }
        XCTAssertEqual(try plan().environment[ProfileEnvironment.profileKey], h.orgB.id, "Third has the most room")
        XCTAssertEqual(FolderModels(env: h.env).report(for: h.folder).account, "Org B")

        // None of the chosen ones is on: the providers, as before.
        for p in [h.orgA, h.orgB] { try Delegates.ClaudeAccounts(env: h.env).set(p.id, on: false) }
        XCTAssertEqual(try plan().environment["ANTHROPIC_BASE_URL"], "http://127.0.0.1:\(Delegates.port)")

        // A chat held outside the choice is not kept there, and one running there is misplaced.
        try allowMoves(h, [h.orgA])
        try hold(h.third, h)
        XCTAssertEqual(try plan(["--resume", chat]).environment[ProfileEnvironment.profileKey], h.orgA.id)
        var open = session(on: h.third, h)
        open.chatAccount = h.third.id
        XCTAssertNotEqual(SessionScanner(env: h.env).assess([open])[0].state, .matches)
    }

    // MARK: Reports

    func testTheReportsCarryTheChoice() throws {
        let h = try setup()
        try limit(h, [h.orgA, h.orgB])
        let commands = FrontEndCommands(service: h.service)
        XCTAssertEqual(try commands.routeList().first?.autoAccounts?.accounts.map(\.id), [h.orgA.id, h.orgB.id])
        XCTAssertEqual(commands.which(folder: h.folder).autoAccounts?.accounts.map(\.name), ["Org A", "Org B"])
        let folder = try XCTUnwrap(commands.state().folders.first { $0.path == h.folder })
        XCTAssertEqual(folder.autoAccounts?.accounts.map(\.organization), [true, true])
        let json = String(decoding: try FrontEndCommands.encode(commands.which(folder: h.folder)), as: UTF8.self)
        XCTAssertTrue(json.contains("\"receivesMoves\" : false"))
    }
}
