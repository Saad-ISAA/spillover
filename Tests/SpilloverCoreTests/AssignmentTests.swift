import Foundation
import XCTest

@testable import SpilloverCore

final class AssignmentTests: XCTestCase {
    private func snapshot(_ id: String, five: Double, seven: Double) -> UsageSnapshot {
        let now = Date()
        return UsageSnapshot(profileId: id, capturedAt: now, windows: [
            .init(kind: .fiveHour, usedPercentage: five, resetsAt: now.addingTimeInterval(4 * 3600)),
            .init(kind: .sevenDay, usedPercentage: seven, resetsAt: now.addingTimeInterval(3 * 86400)),
        ])
    }

    func testSwitchingAFolderToAutoKeepsItsAccount() throws {
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let sccc = try service.profiles.create(displayName: "SCCC")
        let roomy = try service.profiles.create(displayName: "Roomy")
        // Roomy has far more room, so Auto would pick it for a folder starting fresh.
        try UsageStore(env: box.env).save(snapshot(sccc.id, five: 30, seven: 40))
        try UsageStore(env: box.env).save(snapshot(roomy.id, five: 1, seven: 1))
        try UsageStore(env: box.env).save(snapshot(Profile.defaultID, five: 50, seven: 97))
        let project = try box.mkdir("SD-Apps")
        try service.assign(folder: project.path, to: sccc.id)

        try service.assign(folder: project.path, to: Profile.autoID)
        guard case .routed(let p, let route) = service.resolve(folder: project.path) else { return XCTFail() }
        XCTAssertEqual(route.profileId, Profile.autoID)
        XCTAssertEqual(p.id, sccc.id)  // stays on SCCC; nothing moves

        // Once SCCC is full, Auto moves on to the account with the most room.
        try UsageStore(env: box.env).save(snapshot(sccc.id, five: 95, seven: 40))
        guard case .routed(let next, _) = service.resolve(folder: project.path) else { return XCTFail() }
        XCTAssertEqual(next.id, roomy.id)

        // A folder that had no assignment keeps the normal login when switched to Auto (while it
        // has room).
        try UsageStore(env: box.env).save(snapshot(Profile.defaultID, five: 10, seven: 60))
        let other = try box.mkdir("notes")
        try service.assign(folder: other.path, to: Profile.autoID)
        guard case .routed(let kept, _) = service.resolve(folder: other.path) else { return XCTFail() }
        XCTAssertEqual(kept.id, Profile.defaultID)
    }

    func testFoldersWithoutAnAssignmentFollowTheSetting() throws {
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let sccc = try service.profiles.create(displayName: "SCCC")
        let roomy = try service.profiles.create(displayName: "Roomy")
        try UsageStore(env: box.env).save(snapshot(sccc.id, five: 30, seven: 40))
        try UsageStore(env: box.env).save(snapshot(roomy.id, five: 1, seven: 1))
        try UsageStore(env: box.env).save(snapshot(Profile.defaultID, five: 50, seven: 97))
        let assigned = try box.mkdir("assigned")
        try service.assign(folder: assigned.path, to: sccc.id)
        let loose = try box.mkdir("loose")
        let store = AutoPolicyStore(env: box.env)

        // Default: the normal login, environment untouched.
        XCTAssertEqual(service.resolve(folder: loose.path), .unrouted)
        // An account.
        try store.save(AutoPolicy(unassigned: sccc.id))
        guard case .routed(let a, _) = service.resolve(folder: loose.path) else { return XCTFail() }
        XCTAssertEqual(a.id, sccc.id)
        // Auto: the account with the most room.
        try store.save(AutoPolicy(unassigned: Profile.autoID))
        guard case .routed(let b, let route) = service.resolve(folder: loose.path) else { return XCTFail() }
        XCTAssertEqual(b.id, roomy.id)
        XCTAssertEqual(route.profileId, Profile.autoID)
        // Assigned folders are unaffected.
        guard case .routed(let c, _) = service.resolve(folder: assigned.path) else { return XCTFail() }
        XCTAssertEqual(c.id, sccc.id)
        // An account that no longer exists: back to the normal login, never a refusal.
        try store.save(AutoPolicy(unassigned: "gone"))
        XCTAssertEqual(service.resolve(folder: loose.path), .unrouted)
    }
}
