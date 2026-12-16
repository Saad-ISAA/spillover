import Foundation
import XCTest

@testable import SpilloverCore

/// The questions Claude asks before a moved chat can continue on its new account: folder trust
/// carried from the account the chat comes from, and the account question turned off only for
/// chats Spillover was asked to move. Everything runs in a sandboxed home.
final class MoveDialogsTests: XCTestCase {
    private let chatID = "1b671a64-40d5-491e-99b0-da01ff1f3341"

    // MARK: Trust records

    func testTrustCoversTheFolderAndWhatIsInsideItOnly() {
        let state: [String: Any] = [
            "projects": [
                "/Users/example/code": ["hasTrustDialogAccepted": true],
                "/Users/example/other": ["hasTrustDialogAccepted": false],
            ]
        ]
        XCTAssertTrue(ClaudeAccountState.trusts(folder: "/Users/example/code", state: state, caseInsensitive: false))
        XCTAssertTrue(ClaudeAccountState.trusts(folder: "/Users/example/code/app/", state: state, caseInsensitive: false))
        XCTAssertFalse(ClaudeAccountState.trusts(folder: "/Users/example/codebase", state: state, caseInsensitive: false))
        XCTAssertFalse(ClaudeAccountState.trusts(folder: "/Users/example/other", state: state, caseInsensitive: false))
        XCTAssertFalse(ClaudeAccountState.trusts(folder: "/Users/example", state: state, caseInsensitive: false))
        XCTAssertFalse(ClaudeAccountState.trusts(folder: "/Users/example/code", state: [:], caseInsensitive: false))
    }

    func testFirstRunIsDoneOnlyWhenClaudeSaysSo() {
        XCTAssertTrue(ClaudeAccountState.hasCompletedFirstRun(["hasCompletedOnboarding": true]))
        XCTAssertFalse(ClaudeAccountState.hasCompletedFirstRun(["hasCompletedOnboarding": false]))
        XCTAssertFalse(ClaudeAccountState.hasCompletedFirstRun([:]))
    }

    private func accounts(_ box: Sandbox) throws -> (env: SBEnvironment, work: Profile, team: Profile, folder: URL) {
        let store = ProfileStore(env: box.env)
        let work = try store.create(displayName: "work")
        let team = try store.create(displayName: "team")
        let folder = try box.mkdir("code/app")
        return (box.env, work, team, folder)
    }

    func testTrustTheSourceGaveGoesWithTheChatAndNothingElseChanges() throws {
        let box = try Sandbox(caseInsensitive: false)
        let (env, work, team, folder) = try accounts(box)
        try box.write(".spillover/profiles/work/.claude.json", #"{"projects":{"\#(folder.path)":{"hasTrustDialogAccepted":true}}}"#)
        let teamFile = try box.write(
            ".spillover/profiles/team/.claude.json",
            #"{"hasCompletedOnboarding":true,"numStartups":7,"projects":{"/Users/example/x":{"allowedTools":["Read"]}}}"#,
            mode: 0o600)
        let state = ClaudeAccountState(env: env)
        XCTAssertFalse(state.trusts(folder: folder.path, in: team))

        XCTAssertEqual(try state.carryTrust(folder: folder.path, from: work, to: team), .carried)
        XCTAssertTrue(state.trusts(folder: folder.path, in: team))
        let written = try XCTUnwrap(ClaudeAccountState.object(Data(contentsOf: teamFile)))
        XCTAssertEqual(written["hasCompletedOnboarding"] as? Bool, true)
        XCTAssertEqual(written["numStartups"] as? Int, 7)
        let projects = try XCTUnwrap(written["projects"] as? [String: Any])
        XCTAssertEqual((projects["/Users/example/x"] as? [String: Any])?["allowedTools"] as? [String], ["Read"])
        XCTAssertEqual(projects.count, 2, "only the moved chat's folder is added")
        XCTAssertEqual(SafeFS.permissions(of: teamFile), 0o600)
        XCTAssertEqual(try state.carryTrust(folder: folder.path, from: work, to: team), .alreadyTrusted)
    }

    /// Claude writes the folder's real path, whichever way the chat's folder is given. On a Mac
    /// that is /private/tmp for /tmp.
    func testTrustIsLookedUpUnderTheFoldersRealPath() throws {
        let box = try Sandbox()
        let real = try box.mkdir("private/site").path
        let link = box.home.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: box.home.appendingPathComponent("private").path)
        for path in [link + "/site", link + "/site/", real] { XCTAssertEqual(ClaudeAccountState.projectKey(path), real) }
        XCTAssertEqual(ClaudeAccountState.projectKey(link + "/gone"), box.home.appendingPathComponent("private/gone").path)
        XCTAssertNil(ClaudeAccountState.projectKey("site"))
        XCTAssertEqual(ClaudeAccountState.projectKey("/"), "/")
    }

    func testAFolderTheSourceNeverTrustedStaysUntrusted() throws {
        let box = try Sandbox(caseInsensitive: false)
        let (env, work, team, folder) = try accounts(box)
        try box.write(".spillover/profiles/work/.claude.json", #"{"projects":{"\#(folder.path)":{"hasTrustDialogAccepted":false}}}"#)
        let teamFile = try box.write(".spillover/profiles/team/.claude.json", #"{"projects":{}}"#)
        XCTAssertEqual(try ClaudeAccountState(env: env).carryTrust(folder: folder.path, from: work, to: team), .notTrustedBySource)
        XCTAssertEqual(box.read(teamFile), #"{"projects":{}}"#)
    }

    func testAChatMovedToTheDefaultLoginKeepsItsFoldersTrust() throws {
        let box = try Sandbox(caseInsensitive: false)
        let (env, work, _, folder) = try accounts(box)
        try box.write(".spillover/profiles/work/.claude.json", #"{"projects":{"\#(folder.path)":{"hasTrustDialogAccepted":true}}}"#)
        let defaultFile = try box.write(".claude.json", #"{"numStartups":3,"projects":{}}"#, mode: 0o600)
        let state = ClaudeAccountState(env: env)
        let main = Profile.builtInDefault()
        XCTAssertEqual(try state.carryTrust(folder: folder.path, from: work, to: main), .carried)
        XCTAssertTrue(state.trusts(folder: folder.path, in: main))
        let written = try XCTUnwrap(ClaudeAccountState.object(Data(contentsOf: defaultFile)))
        XCTAssertEqual(written["numStartups"] as? Int, 3)
        XCTAssertEqual(SafeFS.permissions(of: defaultFile), 0o600)
    }

    func testUnusableStateFilesAreNeverWritten() throws {
        let box = try Sandbox(caseInsensitive: false)
        let (env, work, team, folder) = try accounts(box)
        try box.write(".spillover/profiles/work/.claude.json", #"{"projects":{"\#(folder.path)":{"hasTrustDialogAccepted":true}}}"#)
        let state = ClaudeAccountState(env: env)

        // Never used for Claude Code: no state file is made up.
        XCTAssertEqual(try state.carryTrust(folder: folder.path, from: work, to: team), .targetNotWritable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.stateFile(for: team).path))

        // Not JSON, or a link: left alone.
        let teamFile = try box.write(".spillover/profiles/team/.claude.json", "{not json")
        XCTAssertEqual(try state.carryTrust(folder: folder.path, from: work, to: team), .targetNotWritable)
        XCTAssertEqual(box.read(teamFile), "{not json")
        try FileManager.default.removeItem(at: teamFile)
        let elsewhere = try box.write("elsewhere.json", #"{"projects":{}}"#)
        try FileManager.default.createSymbolicLink(at: teamFile, withDestinationURL: elsewhere)
        XCTAssertEqual(try state.carryTrust(folder: folder.path, from: work, to: team), .targetNotWritable)
        XCTAssertEqual(box.read(elsewhere), #"{"projects":{}}"#)
    }

    func testHandingAConversationOverCarriesItsFoldersTrust() throws {
        let box = try Sandbox(caseInsensitive: false)
        let (env, work, team, folder) = try accounts(box)
        try box.write(".spillover/profiles/work/.claude.json", #"{"projects":{"\#(folder.path)":{"hasTrustDialogAccepted":true}}}"#)
        try box.write(".spillover/profiles/team/.claude.json", #"{"hasCompletedOnboarding":true}"#)
        try box.write(".spillover/profiles/work/projects/\(ConversationStore.projectKey(cwd: folder.path))/\(chatID).jsonl", "history\n")

        let handoff = try ConversationStore(env: env).ensure(id: chatID, cwd: folder.path, target: team, among: [work, team])
        XCTAssertEqual(handoff, .copied(fromProfile: work.id))
        XCTAssertTrue(ClaudeAccountState(env: env).trusts(folder: folder.path, in: team))
    }

    // MARK: Claude's account question

    func testAMoveDecisionCoversOneChatOnOneAccountForAWhile() throws {
        let box = try Sandbox()
        let consents = MoveConsents(env: box.env)
        let now = Date()
        XCTAssertFalse(consents.allows(chatID, on: "team", now: now))
        try consents.grant(chatID, to: "team", now: now)
        XCTAssertTrue(consents.allows(chatID, on: "team", now: now.addingTimeInterval(60)))
        XCTAssertFalse(consents.allows(chatID, on: "work", now: now), "only the account the person chose")
        XCTAssertFalse(consents.allows("2b671a64-40d5-491e-99b0-da01ff1f3341", on: "team", now: now))
        XCTAssertFalse(consents.allows(chatID, on: "team", now: now.addingTimeInterval(MoveConsents.lifetime + 1)))
        try consents.grant("../../etc", to: "team", now: now)
        XCTAssertFalse(consents.allows("../../etc", on: "team", now: now))
    }

    func testTheLauncherTurnsClaudesAccountQuestionOffOnlyForAMovedChat() throws {
        let box = try Sandbox()
        let claude = try box.fakeExecutable("tools/claude")
        var env = box.env
        env.processEnv = ["SPILLOVER_REAL_CLAUDE": claude.path, "PATH": "/usr/bin"]
        let service = AppService(env: env)
        _ = try service.profiles.create(displayName: "work")
        let team = try service.profiles.create(displayName: "team")
        let project = try box.mkdir("p")
        try service.assign(folder: project.path, to: team.id)
        try box.write(".spillover/profiles/work/projects/\(ConversationStore.projectKey(cwd: project.path))/\(chatID).jsonl", "history\n")
        let request = LaunchRequest(mode: .editorWrapper, cwd: project.path, args: ["--resume=\(chatID)"], environment: env.processEnv)

        guard case .exec(let plain, _) = LaunchPlanner(env: env).plan(request) else { return XCTFail() }
        XCTAssertNil(plain.environment[MoveConsents.accountDialogKey], "a resume nobody asked Spillover for keeps Claude's question")

        try MoveConsents(env: env).grant(chatID, to: team.id)
        guard case .exec(let moved, _) = LaunchPlanner(env: env).plan(request) else { return XCTFail() }
        XCTAssertEqual(moved.environment[MoveConsents.accountDialogKey], "1")
        XCTAssertTrue(LaunchLog(env: env).tail(1).first?.contains("+moved") ?? false)

        // Another chat in the same folder is not covered.
        let other = LaunchRequest(
            mode: .editorWrapper, cwd: project.path, args: ["--resume=2b671a64-40d5-491e-99b0-da01ff1f3341"], environment: env.processEnv)
        guard case .exec(let otherPlan, _) = LaunchPlanner(env: env).plan(other) else { return XCTFail() }
        XCTAssertNil(otherPlan.environment[MoveConsents.accountDialogKey])
    }

    // MARK: Organization accounts

    func testTeamAndEnterprisePlansAreOrganizations() {
        for plan in ["team", "Team", "enterprise", "claude_team", "claude_enterprise"] {
            XCTAssertTrue(AccountPlans.isOrganizationPlan(plan), plan)
        }
        for plan in ["max", "pro", "claude_max", "claude_pro", "free"] {
            XCTAssertFalse(AccountPlans.isOrganizationPlan(plan), plan)
        }
    }

    func testThePlanBelongsToTheLoginItWasAskedFor() throws {
        let box = try Sandbox()
        let env = box.env
        let team = try ProfileStore(env: env).create(displayName: "team")
        let stateFile = ClaudeAccountState(env: env).stateFile(for: team)
        func login(_ user: String, type: String?) throws {
            let type = type.map { #","organizationType":"\#($0)""# } ?? ""
            try Data(#"{"oauthAccount":{"accountUuid":"\#(user)","organizationUuid":"o"\#(type)}}"#.utf8).write(to: stateFile)
        }
        let plans = AccountPlans(env: env)

        // Before Accounts asked Claude: Claude's own record.
        try login("u1", type: "claude_team")
        XCTAssertTrue(plans.isOrganization(team))
        try login("u1", type: nil)
        XCTAssertFalse(plans.isOrganization(team))

        plans.record(AuthStatus(loggedIn: true, subscriptionType: "team"), for: team)
        XCTAssertTrue(plans.isOrganization(team))
        // Another login in the same account does not inherit the plan.
        try login("u2", type: "claude_max")
        XCTAssertFalse(plans.isOrganization(team))
        plans.record(AuthStatus(loggedIn: false, subscriptionType: "team"), for: team)
        XCTAssertFalse(plans.isOrganization(team))
    }

    private func herdrChat(expected: String) -> SessionAssessment {
        let session = RunningSession(
            pid: 10, executable: "/usr/local/bin/claude", cwd: "/Users/example/app", configDir: nil, spilloverProfile: nil,
            startedAt: Date(), conversationId: chatID, herdr: HerdrTerminal(id: "t1", socket: nil))
        return SessionAssessment(session: session, actualProfileId: Profile.defaultID, state: .stale(expected: expected))
    }

    func testAMoveIntoAnOrganizationAccountIsConfirmedFirstAndAutoNeedsPermission() {
        let team = Profile(id: "team", displayName: "Team", configDir: "/Users/example/.spillover/profiles/team")
        let profiles = [Profile.builtInDefault(), team]
        func check(automatic: Bool, confirmed: Bool = false, _ facts: ChatMover.TargetFacts) -> ChatMover.Check {
            ChatMover.check(
                herdrChat(expected: "team"), automatic: automatic, profiles: profiles, demo: false, inProgress: false,
                editorConnected: { _ in true }, loggedOut: { _ in false }, herdr: true, confirmed: confirmed,
                targetFacts: { _ in facts })
        }
        let organization = ChatMover.TargetFacts(isOrganization: true)
        guard case .confirm(let warning, let request) = check(automatic: false, organization) else { return XCTFail() }
        XCTAssertEqual(request.target.id, "team")
        XCTAssertTrue(warning.contains("Team belongs to an organization; its admins may be able to read chats moved there"))
        guard case .start = check(automatic: false, confirmed: true, organization) else { return XCTFail() }

        XCTAssertEqual(check(automatic: true, organization), .skip, "Auto never moves a chat there unless allowed")
        guard case .start = check(automatic: true, ChatMover.TargetFacts(isOrganization: true, allowsAutomaticMoves: true))
        else { return XCTFail() }

        // A personal plan: no question. An account that would stop on Claude's first-run screens:
        // a move the user asked for goes ahead (Spillover then says Claude is waiting), Auto waits.
        guard case .start = check(automatic: false, ChatMover.TargetFacts()) else { return XCTFail() }
        let fresh = ChatMover.TargetFacts(completedFirstRun: false)
        guard case .start = check(automatic: false, fresh) else { return XCTFail() }
        XCTAssertEqual(check(automatic: true, fresh), .skip)
    }

    func testAutoNeverMovesAResumedChatIntoAnOrganizationAccountUnlessAllowed() {
        // No config folder to check: both count as present.
        let work = Profile(id: "work", displayName: "Work", configDir: nil)
        let team = Profile(id: "team", displayName: "Team", configDir: nil)
        let now = Date()
        let full = UsageSnapshot(
            profileId: "work", capturedAt: now,
            windows: [UsageWindow(kind: .fiveHour, usedPercentage: 95, resetsAt: now.addingTimeInterval(3600))])
        var policy = AutoPolicy(order: ["work", "team"])
        let snapshots = ["work": full]
        let profiles = [work, team]
        // The chat lives on Work, which is full; Team has room but belongs to an organization.
        XCTAssertEqual(policy.choose(profiles: profiles, snapshots: snapshots, now: now, preferring: "work", organizations: ["team"])?.id, "work")
        // A new chat is not a move: Team is fine.
        XCTAssertEqual(policy.choose(profiles: profiles, snapshots: snapshots, now: now, organizations: ["team"])?.id, "team")
        policy.organizationMoves = ["team"]
        XCTAssertEqual(policy.choose(profiles: profiles, snapshots: snapshots, now: now, preferring: "work", organizations: ["team"])?.id, "team")
    }

    func testThePolicyCommandAllowsAutoMovesIntoOneOrganizationAccount() throws {
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let team = try service.profiles.create(displayName: "team")
        let front = FrontEndCommands(service: service)
        XCTAssertEqual(AutoPolicyStore(env: box.env).current().organizationMoves, [], "off by default")
        XCTAssertEqual(try front.policy(["org-moves", team.id, "on"]).organizationMoves, [team.id])
        XCTAssertEqual(try front.policy(["org-moves", team.id, "on"]).organizationMoves, [team.id])
        XCTAssertEqual(try front.policy(["org-moves", team.id, "off"]).organizationMoves, [])
        XCTAssertThrowsError(try front.policy(["org-moves", "nobody", "on"]))
        XCTAssertThrowsError(try front.policy(["org-moves", team.id]))
        let old = try JSONDecoder().decode(AutoPolicy.self, from: Data(#"{"version":1}"#.utf8))
        XCTAssertEqual(old.organizationMoves, [])
    }
}
