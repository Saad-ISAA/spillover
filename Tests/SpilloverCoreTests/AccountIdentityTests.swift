import Foundation
import XCTest

@testable import SpilloverCore

final class AccountIdentityTests: XCTestCase {
    private func stateFile(login: String?, org: String = "org-1", cacheFor: String?, five: Int = 21) -> Data {
        var root: [String: Any] = [:]
        if let login { root["oauthAccount"] = ["accountUuid": login, "organizationUuid": org, "emailAddress": "a@example.com"] }
        if let cacheFor {
            root["cachedUsageUtilization"] = [
                "fetchedAtMs": 1_793_712_000_000, "accountUuid": cacheFor,
                "utilization": [
                    "five_hour": ["utilization": five, "resets_at": "2026-11-03T17:00:00.000000+00:00"],
                    "seven_day": ["utilization": 14, "resets_at": "2026-11-09T16:00:00.000000+00:00"],
                ],
            ]
        }
        return try! JSONSerialization.data(withJSONObject: root)
    }

    func testTheFingerprintNamesTheLoginNotTheFile() {
        let a = AccountIdentity.fingerprint(stateFile: stateFile(login: "user-a", cacheFor: nil))
        XCTAssertNotNil(a)
        XCTAssertEqual(a, AccountIdentity.fingerprint(stateFile: stateFile(login: "user-a", cacheFor: "user-a")))
        XCTAssertNotEqual(a, AccountIdentity.fingerprint(stateFile: stateFile(login: "user-b", cacheFor: nil)))
        XCTAssertNotEqual(a, AccountIdentity.fingerprint(stateFile: stateFile(login: "user-a", org: "org-2", cacheFor: nil)))
        XCTAssertNil(AccountIdentity.fingerprint(stateFile: stateFile(login: nil, cacheFor: nil)))
        // Only a hash: no id or email appears in it.
        XCTAssertFalse(a!.contains("user-a"))
    }

    func testAUsageCacheMadeForAnotherLoginIsIgnored() {
        // The normal login was logged in to another account while its cache still held the old one's usage.
        XCTAssertNil(AccountUsageFetcher.parse(stateFile: stateFile(login: "second", cacheFor: "first"), profileId: "default"))
        XCTAssertEqual(
            AccountUsageFetcher.parse(stateFile: stateFile(login: "first", cacheFor: "first"), profileId: "first")?.window(.fiveHour)?.usedPercentage, 21)
    }

    func testAReadingOfANewLoginReplacesTheOldOneAndItsHistory() throws {
        let box = try Sandbox()
        let fetcher = AccountUsageFetcher(env: box.env)
        let now = Date()
        func reading(_ pct: Double, at: Date) -> UsageSnapshot {
            UsageSnapshot(profileId: "default", capturedAt: at, windows: [
                .init(kind: .sevenDay, usedPercentage: pct, resetsAt: now.addingTimeInterval(86400))
            ])
        }
        XCTAssertTrue(fetcher.record(reading(14, at: now), login: "first-login"))
        XCTAssertEqual(UsageHistory(env: box.env).load(profileId: "default").count, 1)
        // Same login, older reading: kept out.
        XCTAssertFalse(fetcher.record(reading(10, at: now.addingTimeInterval(-60)), login: "first-login"))
        // Another login, even with an older time: replaces it, and the history starts again.
        XCTAssertTrue(fetcher.record(reading(97, at: now.addingTimeInterval(-30)), login: "second-login"))
        let stored = UsageStore(env: box.env).load(profileId: "default")
        XCTAssertEqual(stored?.window(.sevenDay)?.usedPercentage, 97)
        XCTAssertEqual(stored?.account, "second-login")
        XCTAssertEqual(UsageHistory(env: box.env).load(profileId: "default").map { $0.sevenDay }, [97])
        XCTAssertTrue(stored!.isFromAnotherLogin(than: "first-login"))
        XCTAssertFalse(stored!.isFromAnotherLogin(than: nil))
    }
}
