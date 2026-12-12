import Foundation
import XCTest

@testable import SpilloverCore

final class ChatMovesTests: XCTestCase {
    let id = "1b671a64-40d5-491e-99b0-da01ff1f3341"
    let cwd = "/Users/example/app"
    /// A Claude binary bundled with the editor extension (whose id is the host of its chat links).
    var editorBinary: String {
        let extensionId = Editor.code.claudeSessionURL(id)?.host ?? ""
        return "/Users/example/.vscode/extensions/\(extensionId)-2.1.310-linux-x64/resources/native-binary/claude"
    }
    let idle = #"{"type":"assistant","message":{"stop_reason":"end_turn","content":[]}}"#
    let tool = #"{"type":"assistant","message":{"stop_reason":"tool_use"}}"#

    private func session(pid: Int32 = 999_999, executable: String? = nil, cwd: String? = "/Users/example/app", conversation: String?) -> RunningSession {
        RunningSession(
            pid: pid, executable: executable ?? editorBinary, cwd: cwd, configDir: nil, spilloverProfile: nil,
            startedAt: Date(timeIntervalSince1970: 1), conversationId: conversation)
    }

    private func assessed(_ s: RunningSession, on actual: String? = Profile.defaultID, _ state: SessionAssessment.State) -> SessionAssessment {
        SessionAssessment(session: s, actualProfileId: actual, state: state)
    }

    @discardableResult
    private func transcript(_ box: Sandbox, _ profileDir: String, _ text: String, quiet: Bool = true) throws -> URL {
        let url = try box.write("\(profileDir)/projects/\(ConversationStore.projectKey(cwd: cwd))/\(id).jsonl", text + "\n")
        if quiet {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-120)], ofItemAtPath: url.path)
        }
        return url
    }

    // MARK: deciding

    func testAutomaticRetryIsHeldOffForTenMinutes() {
        let now = Date()
        var move = ChatMove(conversationId: id, folder: cwd, toProfileId: "work", automatic: true, phase: .waiting)
        XCTAssertTrue(move.inProgress)
        XCTAssertTrue(move.blocksAutomaticRetry(now: now))
        move.phase = .failed("x")
        XCTAssertFalse(move.blocksAutomaticRetry(now: now))
        move.finishedAt = now.addingTimeInterval(-60)
        XCTAssertTrue(move.blocksAutomaticRetry(now: now))
        move.finishedAt = now.addingTimeInterval(-11 * 60)
        XCTAssertFalse(move.blocksAutomaticRetry(now: now))
    }

    func testCheckSaysWhyAMoveCannotStartOnlyWhenAsked() throws {
        let work = Profile(id: "work", displayName: "Work", configDir: "/Users/example/.spillover/profiles/work")
        let profiles = [Profile.builtInDefault(), work]
        func check(_ a: SessionAssessment, automatic: Bool = false, demo: Bool = false, inProgress: Bool = false,
                   connected: Bool = true, loggedOut: Bool = false) -> ChatMover.Check {
            ChatMover.check(a, automatic: automatic, profiles: profiles, demo: demo, inProgress: inProgress,
                            editorConnected: { _ in connected }, loggedOut: { _ in loggedOut })
        }
        let chat = assessed(session(conversation: id), .stale(expected: "work"))
        guard case .start(let request) = check(chat) else { return XCTFail("expected a move") }
        XCTAssertEqual(request.conversationId, id)
        XCTAssertEqual(request.source.id, Profile.defaultID)
        XCTAssertEqual(request.target.id, "work")

        // Nothing to move.
        XCTAssertEqual(check(assessed(session(conversation: id), .matches)), .skip)
        XCTAssertEqual(check(chat, demo: true), .skip)
        XCTAssertEqual(check(chat, inProgress: true), .skip)

        // A terminal chat, a chat without an id, an unconnected editor, a logged-out account:
        // a move the user asked for says why, an automatic one stays silent.
        let terminal = assessed(session(executable: "/usr/local/bin/claude", conversation: id), .stale(expected: "work"))
        let noId = assessed(session(conversation: nil), .stale(expected: "work"))
        for (a, connected, loggedOut) in [(terminal, true, false), (noId, true, false), (chat, false, false), (chat, true, true)] {
            XCTAssertNotEqual(check(a, connected: connected, loggedOut: loggedOut), .skip)
            XCTAssertEqual(check(a, automatic: true, connected: connected, loggedOut: loggedOut), .skip)
        }
        guard case .info(let text) = check(terminal) else { return XCTFail("expected info") }
        XCTAssertTrue(text.contains("claude -r"))
        guard case .error(let notConnected) = check(chat, connected: false) else { return XCTFail("expected error") }
        XCTAssertTrue(notConnected.contains("Setup"))
        guard case .error(let out) = check(chat, loggedOut: true) else { return XCTFail("expected error") }
        XCTAssertTrue(out.contains("Work is not logged in"))
    }

    func testAutomaticCandidatesAreAutoFoldersWithRoomOnTheTarget() throws {
        let work = Profile(id: "work", displayName: "Work", configDir: "/Users/example/.spillover/profiles/work")
        let auto = Route(folder: cwd, profileId: Profile.autoID)
        let chat = assessed(session(conversation: id), .stale(expected: "work"))
        var policy = AutoPolicy()
        policy.moveOpenChats = true
        let autoRouted: (String) -> Resolution = { _ in .routed(profile: work, route: auto) }
        XCTAssertEqual(
            ChatMover.automaticCandidates([chat], policy: policy, moves: [:], snapshots: [:], now: Date(), resolution: autoRouted).count, 1)

        // Off, pinned folders, and chats with a recent move are left alone.
        var off = policy
        off.moveOpenChats = false
        XCTAssertTrue(ChatMover.automaticCandidates([chat], policy: off, moves: [:], snapshots: [:], now: Date(), resolution: autoRouted).isEmpty)
        let pinned: (String) -> Resolution = { _ in .routed(profile: work, route: Route(folder: self.cwd, profileId: "work")) }
        XCTAssertTrue(ChatMover.automaticCandidates([chat], policy: policy, moves: [:], snapshots: [:], now: Date(), resolution: pinned).isEmpty)
        let recent = ChatMove(conversationId: id, folder: cwd, toProfileId: "work", automatic: true, phase: .done, finishedAt: Date())
        XCTAssertTrue(ChatMover.automaticCandidates([chat], policy: policy, moves: [id: recent], snapshots: [:], now: Date(), resolution: autoRouted).isEmpty)
    }

    func testMoveWorkReassignsOnlyWhatTheClickImplies() {
        let work = Profile(id: "work", displayName: "Work", configDir: "/Users/example/.spillover/profiles/work")
        let routes = [
            Route(folder: "/Users/example/a", profileId: "work"),
            Route(folder: "/Users/example/b", profileId: "other"),
        ]
        let resolution: (String) -> Resolution = { folder in
            switch folder {
            case "/Users/example/auto": return .routed(profile: work, route: Route(folder: folder, profileId: Profile.autoID))
            case "/Users/example/b": return .routed(profile: work, route: routes[1])
            default: return .unrouted
            }
        }
        let plan = ChatMover.moveWorkPlan(
            from: "work", routes: routes, openFoldersRunningFrom: ["/Users/example/auto", "/Users/example/b", "/Users/example/free"],
            resolution: resolution)
        XCTAssertEqual(plan.reassign, ["/Users/example/a"])
        XCTAssertEqual(plan.restartOnly, ["/Users/example/auto"])
        // Unassigned open folders only follow when the Default account is the one moved off.
        let fromDefault = ChatMover.moveWorkPlan(
            from: Profile.defaultID, routes: [], openFoldersRunningFrom: ["/Users/example/free"], resolution: resolution)
        XCTAssertEqual(fromDefault.reassign, ["/Users/example/free"])
    }

    func testWindowsGroupChatsByTheAssignedFolder() {
        let work = Profile(id: "work", displayName: "Work", configDir: "/Users/example/.spillover/profiles/work")
        let route = Route(folder: "/Users/example/app", profileId: "work")
        let sessions = [
            assessed(session(pid: 1, cwd: "/Users/example/app/sub", conversation: nil), .matches),
            assessed(session(pid: 2, cwd: "/Users/example/other", conversation: nil), .matches),
            assessed(session(pid: 3, cwd: "/Users/example/app", conversation: nil), .matches),
            assessed(session(pid: 4, cwd: "/tmp/helper", conversation: nil), .background),
        ]
        let windows = ChatMover.windows(sessions) { cwd in
            cwd.hasPrefix("/Users/example/app") ? .routed(profile: work, route: route) : .unrouted
        }
        XCTAssertEqual(windows.map(\.folder), ["/Users/example/app", "/Users/example/other"])
        XCTAssertEqual(windows[0].sessions.map(\.session.pid), [1, 3])
        XCTAssertTrue(ChatMover.isInside("/Users/example/app/sub", folder: "/Users/example/app", caseInsensitive: false))
        XCTAssertFalse(ChatMover.isInside("/Users/example/application", folder: "/Users/example/app", caseInsensitive: false))
        XCTAssertFalse(ChatMover.isInside(nil, folder: "/Users/example/app", caseInsensitive: false))
    }

    func testOutcomeMessages() {
        let work = Profile(id: "work", displayName: "Work", configDir: "/Users/example/.spillover/profiles/work")
        XCTAssertEqual(ChatMover.outcomeMessage(.done, target: work, folder: cwd)?.notice, .success)
        XCTAssertEqual(ChatMover.outcomeMessage(.resumed, target: work, folder: cwd)?.notice, .success)
        XCTAssertEqual(ChatMover.outcomeMessage(.workStopped(nil), target: work, folder: cwd)?.notice, .info)
        XCTAssertEqual(ChatMover.outcomeMessage(.closed, target: work, folder: cwd)?.notice, .info)
        let failed = ChatMover.outcomeMessage(.failed("why"), target: work, folder: cwd)
        XCTAssertEqual(failed?.notice, .error)
        XCTAssertEqual(failed?.text, "Could not move the app chat: why")
        XCTAssertNil(ChatMover.outcomeMessage(.waiting, target: work, folder: cwd))
        XCTAssertTrue(ChatMover.outcomeMessage(.workStopped("no title"), target: work, folder: cwd)!.text.contains("(no title)"))
    }

    // MARK: moving

    func testReadinessWaitsForTheTurnAndBackgroundWork() throws {
        let box = try Sandbox()
        let url = try transcript(box, ".claude", idle)
        XCTAssertTrue(ChatMover.isReady(url, since: nil, acceptStalled: false, waitsForTasks: true))
        try transcript(box, ".claude", tool)
        XCTAssertFalse(ChatMover.isReady(url, since: nil, acceptStalled: true, waitsForTasks: true))
        let task = #"{"type":"user","timestamp":"2026-10-27T21:58:08.100Z","toolUseResult":{"isAsync":true,"agentId":"a1"}}"#
        try transcript(box, ".claude", task + "\n" + idle)
        XCTAssertFalse(ChatMover.isReady(url, since: nil, acceptStalled: false, waitsForTasks: true))
        XCTAssertTrue(ChatMover.isReady(url, since: nil, acceptStalled: false, waitsForTasks: false))
    }

    func testAMoveCopiesTheChatAndEndsAtTheTurnBoundary() async throws {
        let box = try Sandbox()
        let store = ProfileStore(env: box.env)
        let work = try store.create(displayName: "work")
        try transcript(box, ".claude", idle)
        let request = MoveRequest(
            session: session(conversation: id), conversationId: id, cwd: cwd, source: .builtInDefault(), target: work)
        // The pid runs no chat, so ending it finds the chat closed: the copy is still made.
        let ending = try await ChatMover(env: box.env).perform(
            request, automatic: false, profiles: try store.all(),
            stillBehind: { true }, stopsWork: { false }, switching: {}, poll: 0.05, maxWait: 1)
        XCTAssertEqual(ending, .closed)
        XCTAssertNotNil(ConversationStore(env: box.env).transcript(id: id, cwd: cwd, in: work))
    }

    func testAMoveFailsOrIsDroppedWithoutTouchingTheChat() async throws {
        let box = try Sandbox()
        let store = ProfileStore(env: box.env)
        let work = try store.create(displayName: "work")
        let mover = ChatMover(env: box.env)
        let request = MoveRequest(
            session: session(conversation: id), conversationId: id, cwd: cwd, source: .builtInDefault(), target: work)
        do {
            _ = try await mover.perform(
                request, automatic: false, profiles: try store.all(), stillBehind: { true }, stopsWork: { false },
                switching: {}, poll: 0.05, maxWait: 1)
            XCTFail("expected transcriptMissing")
        } catch let error as MoveFailure {
            XCTAssertEqual(error, .transcriptMissing)
        }

        try transcript(box, ".claude", tool)
        do {
            _ = try await mover.perform(
                request, automatic: false, profiles: try store.all(), stillBehind: { true }, stopsWork: { false },
                switching: {}, poll: 0.05, maxWait: 0.2)
            XCTFail("expected stillBusy")
        } catch let error as MoveFailure {
            XCTAssertEqual(error, .stillBusy)
        }
        // An automatic move whose account has room again is dropped.
        let dropped = try await mover.perform(
            request, automatic: true, profiles: try store.all(), stillBehind: { false }, stopsWork: { false },
            switching: {}, poll: 0.05, maxWait: 1)
        XCTAssertEqual(dropped, .dropped)
        XCTAssertNil(ConversationStore(env: box.env).transcript(id: id, cwd: cwd, in: work))
    }

    // MARK: resuming

    // The resume log forgets stops older than a week, so the stop is an hour old.
    private static let stamp: (TimeInterval) -> String = { ago in
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: Date().addingTimeInterval(-ago))
    }
    private let limit = #"{"type":"assistant","timestamp":""# + stamp(3600) + #"","cwd":"/Users/example/app","entrypoint":"claude-vscode","isSidechain":false,"error":"rate_limit","isApiErrorMessage":true,"message":{"content":[{"type":"text","text":"You've hit your 5-hour limit · resets 1:20am"}]}}"#
    private let prompt = #"{"type":"user","timestamp":""# + stamp(4000) + #"","cwd":"/Users/example/app","message":{"content":"build the wallet"}}"#
    private let title = #"{"type":"ai-title","aiTitle":"Wallet","sessionId":"x"}"#

    func testResumeScanRecordsOnlyWhenAsked() throws {
        let box = try Sandbox()
        let store = ProfileStore(env: box.env)
        try transcript(box, ".claude", [prompt, limit, title].joined(separator: "\n"), quiet: false)
        let resumes = ChatResumes(env: box.env)
        let now = Date()

        let looked = resumes.scan(profiles: try store.all(), snapshots: [:], caps: [:], record: false, now: now)
        XCTAssertEqual(looked.chats.map(\.id), [id])
        XCTAssertEqual(looked.chats.first?.targetProfileId, Profile.defaultID)
        XCTAssertEqual(looked.chats.first?.stop.title, "Wallet")
        XCTAssertFalse(looked.chats[0].pausedAtCap)
        XCTAssertTrue(LimitResumeLog(env: box.env).entries().isEmpty)

        _ = resumes.scan(profiles: try store.all(), snapshots: [:], caps: [:], record: true, now: now)
        XCTAssertNotNil(LimitResumeLog(env: box.env).entries()[id])
    }

    func testFrontEndChatCommandsCheckTheirArguments() async throws {
        let box = try Sandbox()
        let commands = FrontEndCommands(service: AppService(env: box.env))
        for bad in [[], ["x"], ["0"], ["1", "2"]] {
            do {
                _ = try await commands.moveChat(bad)
                XCTFail("expected a usage error for \(bad)")
            } catch is FrontEndCommands.UsageError {}
        }
        // A pid with no chat is reported, not an error.
        let none = try await commands.moveChat(["999999"])
        XCTAssertEqual(none.outcome, "skipped")
        XCTAssertEqual(none.notice, "info")

        XCTAssertThrowsError(try commands.prepareResume([])) { XCTAssertTrue($0 is FrontEndCommands.UsageError) }
        XCTAssertThrowsError(try commands.prepareResume(["../x"])) { XCTAssertTrue($0 is FrontEndCommands.UsageError) }
        XCTAssertThrowsError(try commands.prepareResume([id])) { XCTAssertTrue($0 is FrontEndCommands.UsageError) }
    }

    func testCheckListsStoppedChatsAndPrepareReadiesThem() throws {
        let box = try Sandbox()
        try transcript(box, ".claude", [prompt, limit, title].joined(separator: "\n"), quiet: false)
        let commands = FrontEndCommands(service: AppService(env: box.env))
        let check = commands.resumeCheck()
        XCTAssertEqual(check.stoppedChats.map(\.conversationId), [id])
        let json = String(decoding: try FrontEndCommands.encode(check), as: UTF8.self)
        XCTAssertTrue(json.contains("\"stoppedChats\""))
        XCTAssertTrue(json.contains("\"due\""))

        // No process runs the chat, so it is ready for its next message at once.
        let ready = try commands.prepareResume([id])
        XCTAssertEqual(ready.outcome, "ready")
        XCTAssertEqual(ready.targetProfileId, Profile.defaultID)
        XCTAssertEqual(LimitResumeLog(env: box.env).entries()[id]?.outcome, "ready")
    }

    func testOnlyAnAutomaticMoveTellsTheChatToResume() {
        XCTAssertTrue(ChatMover.tellsMovedChatToResume(automatic: true, hadBackgroundWork: true, resumeChats: true))
        // Moved by the person (from a window, the app or a mod): never typed into.
        XCTAssertFalse(ChatMover.tellsMovedChatToResume(automatic: false, hadBackgroundWork: true, resumeChats: true))
        XCTAssertFalse(ChatMover.tellsMovedChatToResume(automatic: true, hadBackgroundWork: false, resumeChats: true))
        XCTAssertFalse(ChatMover.tellsMovedChatToResume(automatic: true, hadBackgroundWork: true, resumeChats: false))
    }
}
