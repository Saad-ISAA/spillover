import Foundation
import XCTest

@testable import SpilloverCore

final class CapsTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_000_000)

    private func snapshot(
        _ id: String, five: Double, seven: Double, sevenResetsIn: TimeInterval = 3 * 86400, at: Date? = nil
    ) -> UsageSnapshot {
        let t = at ?? now
        return UsageSnapshot(profileId: id, capturedAt: t, windows: [
            .init(kind: .fiveHour, usedPercentage: five, resetsAt: t.addingTimeInterval(4 * 3600)),
            .init(kind: .sevenDay, usedPercentage: seven, resetsAt: t.addingTimeInterval(sevenResetsIn)),
        ])
    }

    func testAnAccountAtItsCapCountsAsFullForAuto() throws {
        let box = try Sandbox()
        let sumair = Profile(id: "sumair", displayName: "Sumair", configDir: try box.mkdir("s").path)
        let other = Profile(id: "other", displayName: "Other", configDir: try box.mkdir("o").path)
        let policy = AutoPolicy(order: ["sumair", "other"], caps: ["sumair": AccountCap(fiveHour: 70, sevenDay: 70)])
        // Week at 72% with a 70% cap: full for Auto, though far below the 90% threshold.
        let snaps = ["sumair": snapshot("sumair", five: 5, seven: 72), "other": snapshot("other", five: 40, seven: 60)]
        XCTAssertEqual(policy.capReached(snaps["sumair"], now: now)?.kind, .sevenDay)
        XCTAssertTrue(policy.isFull(snaps["sumair"], now: now))
        XCTAssertTrue(policy.isNearlyOut(snaps["sumair"], now: now))
        XCTAssertEqual(policy.choose(profiles: [sumair, other], snapshots: snaps, now: now)?.id, "other")
        // A folder on Sumair leaves it at the cap; a chat held by Sumair is not kept there either.
        XCTAssertEqual(policy.choose(profiles: [sumair, other], snapshots: snaps, now: now, preferring: "sumair", current: "sumair")?.id, "other")
        // Below the caps it is an ordinary account again (the most room wins).
        let fresh = ["sumair": snapshot("sumair", five: 5, seven: 10), "other": snapshot("other", five: 40, seven: 60)]
        XCTAssertNil(policy.capReached(fresh["sumair"], now: now))
        XCTAssertEqual(policy.choose(profiles: [sumair, other], snapshots: fresh, now: now)?.id, "sumair")
        // The 5-hour cap on its own.
        let busy = ["sumair": snapshot("sumair", five: 71, seven: 10), "other": snapshot("other", five: 40, seven: 60)]
        XCTAssertEqual(policy.capReached(busy["sumair"], now: now)?.kind, .fiveHour)
        // Nobody has room: an account not at a cap is preferred, however used.
        let full = ["sumair": snapshot("sumair", five: 75, seven: 10), "other": snapshot("other", five: 95, seven: 60)]
        XCTAssertEqual(policy.choose(profiles: [sumair, other], snapshots: full, now: now)?.id, "other")
    }

    func testCapsAreStoredAndCheckedForSense() throws {
        let box = try Sandbox()
        try SafeFS.ensureDir(box.env.paths.root)
        let store = AutoPolicyStore(env: box.env)
        XCTAssertEqual(store.current().caps, [:])
        try store.save(AutoPolicy(caps: ["sumair": AccountCap(sevenDay: 70)]))
        XCTAssertEqual(store.current().caps["sumair"], AccountCap(sevenDay: 70))
        try SafeFS.writeAtomic(Data(#"{"version":1,"caps":{"x":{"sevenDay":250}}}"#.utf8), to: box.env.paths.autoPolicyFile)
        guard case .corrupt = store.load() else { return XCTFail("expected corrupt") }
    }

    func testRoomAfterACapStartsWhenTheCappedWindowResets() {
        let paused = now
        let cap = AccountCap(sevenDay: 70)
        let atCap = snapshot("s", five: 5, seven: 72, sevenResetsIn: 3600)
        // Still at the cap: no room, resumed a minute after the week resets.
        XCTAssertNil(LimitStops.roomSince(atCap, after: paused, now: now, cap: cap))
        XCTAssertEqual(LimitStops.expectedResume(atCap, now: now, cap: cap), now.addingTimeInterval(3600 + LimitStops.grace))
        // Without the cap, 72% is plenty of room.
        XCTAssertNotNil(LimitStops.roomSince(atCap, after: paused.addingTimeInterval(-60), now: now))
        // After the reset, the room dates from it.
        let later = now.addingTimeInterval(3700)
        XCTAssertEqual(LimitStops.roomSince(atCap, after: paused, now: later, cap: cap), now.addingTimeInterval(3600))
    }

    func testAFolderAssignedToACappedAccountStartsNoChats() throws {
        let box = try Sandbox()
        let claude = try box.fakeExecutable("tools/claude")
        var env = box.env
        env.processEnv = ["SPILLOVER_REAL_CLAUDE": claude.path, "PATH": "/usr/bin"]
        let service = AppService(env: env)
        let sumair = try service.profiles.create(displayName: "Sumair")
        let project = try box.mkdir("p")
        try service.assign(folder: project.path, to: sumair.id)
        try AutoPolicyStore(env: env).save(AutoPolicy(caps: [sumair.id: AccountCap(sevenDay: 70)]))
        // The launcher reads the clock, so this reading is from now.
        try UsageStore(env: env).save(snapshot(sumair.id, five: 5, seven: 71, sevenResetsIn: 86400, at: Date()))
        func plan(_ args: [String]) -> LaunchDecision {
            LaunchPlanner(env: env).plan(LaunchRequest(mode: .editorWrapper, cwd: project.path, args: args, environment: env.processEnv))
        }
        guard case .refuse(let message) = plan(["--output-format", "stream-json"]) else { return XCTFail("chat should be refused") }
        XCTAssertTrue(message.contains("weekly cap"))
        // Commands (logins, status checks) still run.
        guard case .exec = plan(["auth", "status", "--json"]) else { return XCTFail("command should run") }
        // Below the cap, chats start as usual.
        try UsageStore(env: env).save(snapshot(sumair.id, five: 5, seven: 40, at: Date()))
        guard case .exec = plan(["--output-format", "stream-json"]) else { return XCTFail("chat should start") }
    }

    func testPausedChatsAreListedUntilSomeoneWritesToThem() throws {
        let box = try Sandbox()
        let store = ProfileStore(env: box.env)
        let sumair = try store.create(displayName: "Sumair")
        let id = "aa2b4c04-b973-4b65-852b-9336da28ecc1"
        let cwd = "/Users/example/Code/shop"
        let transcript = URL(fileURLWithPath: sumair.configDir!).appendingPathComponent("projects/\(ConversationStore.projectKey(cwd: cwd))/\(id).jsonl")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        let reply = #"{"type":"assistant","timestamp":"2026-10-30T20:00:00.000Z","message":{"content":[{"type":"text","text":"Done."}]}}"#
        try Data((reply + "\n" + #"{"type":"ai-title","aiTitle":"Wallet","sessionId":"x"}"# + "\n").utf8).write(to: transcript)

        let pauses = CapPauses(env: box.env)
        try SafeFS.ensureDir(box.env.paths.root)
        let pausedAt = ISO8601DateFormatter().date(from: "2026-10-30T20:05:00Z")!
        pauses.record(conversationId: id, .init(cwd: cwd, title: nil, profileId: sumair.id, pausedAt: pausedAt))
        let stops = pauses.stops(profiles: try store.all(), now: pausedAt.addingTimeInterval(60))
        XCTAssertEqual(stops.map(\.conversationId), [id])
        XCTAssertEqual(stops.first?.title, "Wallet")
        XCTAssertEqual(stops.first?.profileId, sumair.id)

        // Someone wrote to it after the pause (Spillover's resume, or the user): no longer listed.
        let prompt = #"{"type":"user","timestamp":"2026-10-30T21:00:00.000Z","message":{"content":"Your usage limit has reset. Please resume all work."}}"#
        let handle = try FileHandle(forWritingTo: transcript)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((prompt + "\n").utf8))
        try handle.close()
        XCTAssertTrue(pauses.stops(profiles: try store.all(), now: pausedAt.addingTimeInterval(7200)).isEmpty)
        XCTAssertTrue(pauses.all().isEmpty)
    }
}
