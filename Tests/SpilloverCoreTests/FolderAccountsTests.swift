import Foundation
import XCTest

@testable import SpilloverCore

/// Which of the owner's Claude accounts a folder set to a tier starts its chats on: its own (the
/// default), any switched-on one, or none. Temporary homes, stand-in accounts (a made-up login and
/// a limit reading) and a fake runner only.
final class FolderAccountsTests: XCTestCase {
    private let now = Date()
    private let args = ["--output-format", "stream-json"]

    /// A home with a provider and a Quick tier, a gateway that answers, a folder assigned to the
    /// account "Home" (40% used) and the account "Roomy" (10% used), both signed in.
    private func setup() throws -> (box: Sandbox, runner: FakeRunner, folder: String, home: Profile, roomy: Profile) {
        let box = try Sandbox(processEnv: ["PATH": "/usr/bin:/bin", "SPILLOVER_REAL_CLAUDE": "/usr/bin/true"])
        let delegates = Delegates(env: box.env)
        try delegates.addProvider(name: "selfhosted", kind: .openai, baseURL: "http://127.0.0.1:9999/v1", models: ["day-a"])
        try delegates.setTier(.quick, models: ["day-a"], claude: .haiku)
        try delegates.setKey("selfhosted", key: "provider-secret")
        let runner = FakeRunner()
        runner.gateway(in: delegates.folder.path)
        runner.handler = { exe, _ in CommandResult(status: exe.hasSuffix("curl") ? 0 : 7) }
        let home = try account("Home", used: 40, box)
        let roomy = try account("Roomy", used: 10, box)
        let folder = try box.mkdir("project").path
        try AppService(env: box.env).assign(folder: folder, to: home.id)
        try FolderModels(env: box.env).set(folder: folder, to: .tier(.quick))
        return (box, runner, folder, home, roomy)
    }

    private func account(_ name: String, used: Double, _ box: Sandbox) throws -> Profile {
        let p = try ProfileStore(env: box.env).create(displayName: name)
        try Data(#"{"oauthAccount":{"accountUuid":"u-\#(p.id)","organizationUuid":"o"}}"#.utf8)
            .write(to: ClaudeAccountState(env: box.env).stateFile(for: p))
        try UsageStore(env: box.env).save(UsageSnapshot(
            profileId: p.id, capturedAt: now,
            windows: [UsageWindow(kind: .fiveHour, usedPercentage: used, resetsAt: now.addingTimeInterval(2 * 3600))]))
        return p
    }

    private func plan(_ s: (box: Sandbox, runner: FakeRunner, folder: String, home: Profile, roomy: Profile), env extra: [String: String] = [:], args more: [String] = []) throws -> LaunchPlan {
        let environment = s.box.env.processEnv.merging(extra) { $1 }
        let decision = LaunchPlanner(env: s.box.env, runner: s.runner).plan(LaunchRequest(mode: .shellShim, cwd: s.folder, args: args + more, environment: environment))
        guard case .exec(let plan, _) = decision else { throw SafeFS.Failure(description: "refused: \(decision)") }
        return plan
    }

    private func model(_ p: LaunchPlan) -> String? { p.extraArgs.last { $0.hasPrefix("--model=") }.map { String($0.dropFirst(8)) } }

    // MARK: The setting

    func testAFolderSetBeforeThereWasAChoiceReadsAsItsOwnAccount() throws {
        let s = try setup()
        defer { withExtendedLifetime(s.box) {} }
        let store = FolderModels(env: s.box.env)
        try s.box.write(".spillover/folder-models.json", #"{"version": 1, "folders": [{"folder": "\#(s.folder)", "runsOn": "tier:quick"}]}"#, mode: 0o600)
        XCTAssertEqual(store.choice(for: s.folder)?.accounts, .own)
        XCTAssertEqual(store.report(for: s.folder).accounts, "own")
        // One from a newer version is never taken for another account.
        try s.box.write(".spillover/folder-models.json", #"{"version": 1, "folders": [{"folder": "\#(s.folder)", "runsOn": "tier:quick", "accounts": "newer"}]}"#, mode: 0o600)
        XCTAssertEqual(store.choice(for: s.folder)?.accounts, .off)

        try store.setAccounts(folder: s.folder, .any)
        XCTAssertEqual(store.choice(for: try s.box.mkdir("project/below").path)?.accounts, .any, "folders below follow")
        try store.set(folder: s.folder, to: .tier(.heavy))
        XCTAssertEqual(store.choice(for: s.folder)?.accounts, .any, "another tier keeps the choice")
        try store.set(folder: s.folder, to: .claude(.haiku))
        XCTAssertThrowsError(try store.setAccounts(folder: s.folder, .any)) {
            XCTAssertEqual($0 as? FolderModels.Failure, .notATier(s.folder))
        }
        try store.set(folder: s.folder, to: .tier(.quick))
        XCTAssertEqual(store.choice(for: s.folder)?.accounts, .own, "a model in between drops it")
    }

    // MARK: Each choice

    func testOwnStartsOnTheFoldersAccountOnlyWhenItIsSwitchedOnAndUnderItsCap() throws {
        let s = try setup()
        defer { withExtendedLifetime(s.box) {} }
        let accounts = Delegates.ClaudeAccounts(env: s.box.env)
        try accounts.set(s.roomy.id, on: true)

        // Only another account is on: the providers, as before.
        var p = try plan(s)
        XCTAssertEqual(p.environment["ANTHROPIC_BASE_URL"], "http://127.0.0.1:\(Delegates.port)")
        XCTAssertEqual(model(p), "day-a")

        try accounts.set(s.home.id, on: true)
        p = try plan(s, env: ["ANTHROPIC_BASE_URL": "http://elsewhere", Delegates.chatAccountKey: s.roomy.id])
        XCTAssertEqual(model(p), "haiku")
        XCTAssertEqual(p.environment[ProfileEnvironment.configDirKey], s.home.configDir, "the folder's own account, though Roomy has more room")
        XCTAssertNil(p.environment[Delegates.chatAccountKey], "its own account needs no mark, and an inherited one is dropped")
        XCTAssertNil(p.environment["ANTHROPIC_AUTH_TOKEN"])
        XCTAssertTrue(LaunchLog(env: s.box.env).tail(1).first?.contains("+account:haiku") == true)
        XCTAssertEqual(FolderModels(env: s.box.env).report(for: s.folder).account, "Home")

        // Past its cap: the providers.
        try accounts.setCap(s.home.id, percent: 30)
        XCTAssertEqual(model(try plan(s)), "day-a")
    }

    func testAnyStartsOnTheAccountWithTheMostLimitLeftAndMarksTheChat() throws {
        let s = try setup()
        defer { withExtendedLifetime(s.box) {} }
        let accounts = Delegates.ClaudeAccounts(env: s.box.env)
        try accounts.set(s.home.id, on: true)
        try accounts.set(s.roomy.id, on: true)
        try FolderModels(env: s.box.env).setAccounts(folder: s.folder, .any)

        let p = try plan(s)
        XCTAssertEqual(model(p), "haiku")
        XCTAssertEqual(p.environment[ProfileEnvironment.configDirKey], s.roomy.configDir)
        XCTAssertEqual(p.environment[ProfileEnvironment.profileKey], s.roomy.id)
        XCTAssertEqual(p.environment[Delegates.chatAccountKey], s.roomy.id)
        XCTAssertNil(p.environment["ANTHROPIC_BASE_URL"])
        XCTAssertTrue(LaunchLog(env: s.box.env).tail(1).first?.contains("+other-account") == true, "the launch log says so")
        XCTAssertEqual(FolderModels(env: s.box.env).report(for: s.folder).account, "Roomy")
    }

    /// *Any account* is for new chats: a resumed or continued conversation is never given a
    /// newly picked account. It stays where its history is.
    func testAResumedChatStaysOnTheAccountThatHoldsItsHistory() throws {
        let s = try setup()
        defer { withExtendedLifetime(s.box) {} }
        let busy = try account("Busy", used: 60, s.box)
        let accounts = Delegates.ClaudeAccounts(env: s.box.env)
        for p in [s.home, s.roomy, busy] { try accounts.set(p.id, on: true) }
        try FolderModels(env: s.box.env).setAccounts(folder: s.folder, .any)
        func hold(_ id: String, on p: Profile) throws {
            let dir = URL(fileURLWithPath: try XCTUnwrap(p.configDir))
                .appendingPathComponent("projects/\(ConversationStore.projectKey(cwd: s.folder))", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(#"{"type":"user","sessionId":"\#(id)"}"#.utf8).write(to: dir.appendingPathComponent("\(id).jsonl"))
        }
        let onHome = "11111111-1111-4111-8111-111111111111"
        let onBusy = "22222222-2222-4222-8222-222222222222"
        try hold(onHome, on: s.home)
        try hold(onBusy, on: busy)

        // Held by the folder's own account: it stays there, unmarked, though Roomy has more room.
        var p = try plan(s, args: ["--resume", onHome])
        XCTAssertEqual(p.environment[ProfileEnvironment.configDirKey], s.home.configDir)
        XCTAssertNil(p.environment[Delegates.chatAccountKey])
        // Held by another account (Busy, never the pick): it stays on Busy, marked as Busy's chat.
        p = try plan(s, args: ["--resume=\(onBusy)"])
        XCTAssertEqual(p.environment[ProfileEnvironment.configDirKey], busy.configDir)
        XCTAssertEqual(p.environment[Delegates.chatAccountKey], busy.id)
        XCTAssertFalse(ConversationStore(env: s.box.env).holders(id: onBusy, cwd: s.folder, among: [s.roomy]).count > 0,
            "its history is not copied to the account with the most room")
        // --continue and a bare --resume pick up a chat too: no new pick.
        for more in [["--continue"], ["-c"], ["--resume"]] {
            p = try plan(s, args: more)
            XCTAssertEqual(p.environment[ProfileEnvironment.configDirKey], s.home.configDir, "\(more)")
            XCTAssertNil(p.environment[Delegates.chatAccountKey], "\(more)")
        }
        // A new chat still takes the pick.
        XCTAssertEqual(try plan(s).environment[Delegates.chatAccountKey], s.roomy.id)
    }

    func testOffLeavesFolderChatsAsTheyWere() throws {
        let s = try setup()
        defer { withExtendedLifetime(s.box) {} }
        let accounts = Delegates.ClaudeAccounts(env: s.box.env)
        try accounts.set(s.home.id, on: true)
        try accounts.set(s.roomy.id, on: true)
        try FolderModels(env: s.box.env).setAccounts(folder: s.folder, .off)
        let p = try plan(s)
        XCTAssertEqual(model(p), "day-a")
        XCTAssertNotEqual(p.environment[ProfileEnvironment.configDirKey], s.roomy.configDir)
        XCTAssertNil(p.environment[Delegates.chatAccountKey])
    }

    func testPausedOrANestedRunNeverStartsOnAnAccount() throws {
        let s = try setup()
        defer { withExtendedLifetime(s.box) {} }
        try Delegates.ClaudeAccounts(env: s.box.env).set(s.roomy.id, on: true)
        try FolderModels(env: s.box.env).setAccounts(folder: s.folder, .any)
        XCTAssertEqual(try plan(s, env: [Delegates.runMarker: "1"]).environment[Delegates.chatAccountKey], nil)
        XCTAssertEqual(try plan(s, env: ["SPILLOVER_DELEGATE_MODEL": "day-a"]).environment[Delegates.chatAccountKey], nil)
        try Delegates(env: s.box.env).pause()
        let p = try plan(s)
        XCTAssertNil(p.environment[Delegates.chatAccountKey])
        XCTAssertEqual(model(p), "haiku", "paused: the tier's Claude model on the folder's account, as before")
        XCTAssertNotEqual(p.environment[ProfileEnvironment.configDirKey], s.roomy.configDir)
    }

    // MARK: The scanner

    func testAChatStartedOnAnotherAccountIsThatAccountsChat() throws {
        let s = try setup()
        defer { withExtendedLifetime(s.box) {} }
        let scanner = SessionScanner(env: s.box.env)
        func session(marked: String?) -> RunningSession {
            var r = RunningSession(
                pid: 4321, executable: "/usr/bin/claude", cwd: s.folder, configDir: s.roomy.configDir, spilloverProfile: s.roomy.id,
                startedAt: now)
            r.chatAccount = marked
            return r
        }
        XCTAssertEqual(scanner.assess([session(marked: s.roomy.id)]).first?.state, .matches)
        XCTAssertEqual(scanner.assess([session(marked: s.roomy.id).with(conversationId: "c-1")]).first?.state, .matches, "kept when the chat changes")
        XCTAssertEqual(scanner.assess([session(marked: nil)]).first?.state, .stale(expected: s.home.id), "unmarked, it is misplaced")
        XCTAssertEqual(scanner.assess([session(marked: s.home.id)]).first?.state, .stale(expected: s.home.id), "a mark naming another account counts for nothing")
        XCTAssertTrue(SessionScanner.keptVariables.contains(Delegates.chatAccountKey))
    }
}
