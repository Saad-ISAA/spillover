import Foundation
import XCTest

@testable import SpilloverCore

final class LoginWatchTests: XCTestCase {
    private func state(_ user: String, email: String, org: String = "Acme") -> String {
        let root: [String: Any] = [
            "oauthAccount": ["accountUuid": user, "organizationUuid": "org-\(user)", "emailAddress": email, "organizationName": org]
        ]
        return String(data: try! JSONSerialization.data(withJSONObject: root), encoding: .utf8)!
    }

    private func login(_ f: String) -> LoginWatch.Login {
        LoginWatch.Login(fingerprint: f, email: nil, organization: nil)
    }

    func testALoginIsReadMaskedFromTheStateFile() {
        let l = LoginWatch.login(stateFile: Data(state("user-a", email: "jane.doe@example.com").utf8))
        XCTAssertEqual(l?.email, "j***@example.com")
        XCTAssertEqual(l?.organization, "Acme")
        XCTAssertEqual(l?.label, "j***@example.com (Acme)")
        XCTAssertNotNil(l?.fingerprint)
        XCTAssertNil(LoginWatch.login(stateFile: Data("{}".utf8)))
    }

    func testAFirstLookOnlyRecordsTheLogin() {
        let out = LoginWatch.step(.init(), found: ["work": login("a")], now: Date())
        XCTAssertEqual(out.seen["work"], login("a"))
        XCTAssertTrue(out.changes.isEmpty)
    }

    func testAnotherLoginKeepsAWarningFromTheFirstLogin() {
        var store = LoginWatch.step(.init(), found: ["work": login("a")], now: Date())
        store = LoginWatch.step(store, found: ["work": login("b")], now: Date())
        XCTAssertEqual(store.changes.map(\.to), [login("b")])
        store = LoginWatch.step(store, found: ["work": login("c")], now: Date())
        XCTAssertEqual(store.changes.count, 1)
        XCTAssertEqual(store.changes.first?.from, login("a"))
        XCTAssertEqual(store.changes.first?.to, login("c"))
    }

    func testGoingBackToTheFirstLoginClearsTheWarning() {
        var store = LoginWatch.step(.init(), found: ["work": login("a")], now: Date())
        store = LoginWatch.step(store, found: ["work": login("b")], now: Date())
        store = LoginWatch.step(store, found: ["work": login("a")], now: Date())
        XCTAssertTrue(store.changes.isEmpty)
    }

    func testALoggedOutAccountKeepsWhatWasSeen() {
        var store = LoginWatch.step(.init(), found: ["work": login("a")], now: Date())
        store = LoginWatch.step(store, found: [:], now: Date())
        XCTAssertEqual(store.seen["work"], login("a"))
        store = LoginWatch.step(store, found: ["work": login("b")], now: Date())
        XCTAssertEqual(store.changes.first?.from, login("a"))
    }

    func testAChangeShowsInStateAndDoctorUntilTheUserSaysItIsRight() throws {
        let box = try Sandbox()
        try box.mkdir(".spillover")
        try box.write(".claude.json", state("user-a", email: "kim@example.com"))
        let watch = LoginWatch(env: box.env)
        let profiles = [Profile.builtInDefault()]
        XCTAssertTrue(watch.observe(profiles).isEmpty)

        try box.write(".claude.json", state("user-b", email: "sam@example.org", org: "Other"))
        let report = StateReport.build(env: box.env, sessions: [])
        XCTAssertEqual(report.loginChanges.count, 1)
        XCTAssertEqual(report.loginChanges.first?.from, "k***@example.com (Acme)")
        XCTAssertEqual(report.loginChanges.first?.to, "s***@example.org (Other)")

        let warned = Doctor(env: box.env, keychain: nil).run().filter { $0.id.hasPrefix("login-change-") }
        XCTAssertEqual(warned.map(\.status), [.warning])

        XCTAssertTrue(try watch.dismiss(Profile.defaultID))
        XCTAssertFalse(try watch.dismiss(Profile.defaultID))
        XCTAssertTrue(StateReport.build(env: box.env, sessions: []).loginChanges.isEmpty)
        XCTAssertTrue(watch.pending().isEmpty)
    }

    func testNothingIsWrittenBeforeSpilloverHasAFolder() throws {
        let box = try Sandbox()
        try box.write(".claude.json", state("user-a", email: "kim@example.com"))
        LoginWatch(env: box.env).observe([Profile.builtInDefault()])
        XCTAssertFalse(FileManager.default.fileExists(atPath: box.home.appendingPathComponent(".spillover").path))
    }
}
