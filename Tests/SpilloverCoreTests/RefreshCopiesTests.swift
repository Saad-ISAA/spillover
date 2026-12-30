import XCTest

@testable import SpilloverCore

/// After an update, the copies in ~/.spillover/bin follow the installed programs.
final class RefreshCopiesTests: XCTestCase {
    private var box: Sandbox!
    private var package: URL { box.home.appendingPathComponent("usr/bin", isDirectory: true) }
    private var setup: Setup { Setup(env: box.env) }

    override func setUpWithError() throws { box = try Sandbox() }

    private func copy(_ name: String) -> URL { box.env.paths.binDir.appendingPathComponent(name) }

    private func install(_ version: String) throws {
        for name in ["spillover", "spillover-launch"] { try box.write("usr/bin/\(name)", "\(name) \(version)", mode: 0o755) }
    }

    /// Copies made by an earlier version, an hour ago.
    private func makeCopies(_ version: String, at date: Date = Date(timeIntervalSinceNow: -3600)) throws {
        for name in ["spillover", "spillover-launch"] {
            try box.write(".spillover/bin/\(name)", "\(name) \(version)", mode: 0o755)
            try setDate(date, name)
        }
    }

    private func setDate(_ date: Date, _ name: String) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: copy(name).path)
    }

    private func date(_ url: URL) throws -> Date {
        try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
    }

    func testOlderCopiesBecomeTheInstalledPrograms() throws {
        try makeCopies("1")
        try install("2")
        // Built long before the copies were made, as a package can be.
        for name in ["spillover", "spillover-launch"] {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -86400)], ofItemAtPath: package.appendingPathComponent(name).path)
        }
        let settings = try box.write(".spillover/routes.json", "{}")
        let before = try date(settings)

        let steps = setup.refreshCopies(from: package, onlyOlder: true)
        XCTAssertEqual(steps.map(\.name), ["spillover-launch", "spillover"])
        XCTAssertTrue(steps.allSatisfy(\.ok))
        for name in ["spillover", "spillover-launch"] {
            XCTAssertEqual(box.read(copy(name)), "\(name) 2")
            XCTAssertEqual(SafeFS.permissions(of: copy(name)), 0o755)
        }
        // Nothing else appears or changes, and no temporary file is left.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: box.env.paths.binDir.path).sorted(), ["spillover", "spillover-launch"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: box.env.paths.root.path).sorted(), ["bin", "routes.json"])
        XCTAssertEqual(try date(settings), before)
        XCTAssertEqual(setup.refreshCopies(from: package, onlyOlder: true), [])
    }

    /// The Mac app compared the launcher only, so a new `spillover` next to the same launcher was missed.
    func testEachProgramIsCheckedOnItsOwn() throws {
        for onlyOlder in [true, false] {
            try makeCopies("1")
            try install("1")
            try box.write("usr/bin/spillover", "spillover 2", mode: 0o755)
            XCTAssertEqual(setup.refreshCopies(from: package, onlyOlder: onlyOlder).map(\.name), ["spillover"])
            XCTAssertEqual(box.read(copy("spillover")), "spillover 2")
        }
    }

    func testACopyNewerThanThePackageStaysUnlessAnyDifferenceCounts() throws {
        try install("1")
        try makeCopies("2", at: Date(timeIntervalSinceNow: 60))
        XCTAssertEqual(setup.refreshCopies(from: package, onlyOlder: true), [])
        XCTAssertEqual(box.read(copy("spillover")), "spillover 2")
        XCTAssertEqual(setup.refreshCopies(from: package, onlyOlder: false).count, 2)
        XCTAssertEqual(box.read(copy("spillover")), "spillover 1")
    }

    func testTheSameProgramIsNotWrittenAgain() throws {
        try makeCopies("1")
        try install("1")
        let inode = { try FileManager.default.attributesOfItem(atPath: self.copy("spillover").path)[.systemFileNumber] as? Int }
        let before = try inode()
        XCTAssertEqual(setup.refreshCopies(from: package, onlyOlder: true), [])
        XCTAssertEqual(try inode(), before)
        XCTAssertGreaterThan(try date(copy("spillover")), Date(timeIntervalSinceNow: -600), "dated now, so it is not read again")
    }

    func testNothingIsInstalledAndLinksStay() throws {
        try install("2")
        XCTAssertEqual(setup.refreshCopies(from: package, onlyOlder: true), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: box.env.paths.root.path))

        // The person's own link to another build: neither it nor what it points at changes.
        let build = try box.write("src/spillover", "my build", mode: 0o755)
        try box.mkdir(".spillover/bin")
        try FileManager.default.createSymbolicLink(at: copy("spillover"), withDestinationURL: build)
        XCTAssertEqual(setup.refreshCopies(from: package, onlyOlder: false), [])
        XCTAssertEqual(box.read(build), "my build")

        // No package here (any more).
        try makeCopiesOfLauncher()
        XCTAssertEqual(setup.refreshCopies(from: box.home.appendingPathComponent("none"), onlyOlder: false), [])
        XCTAssertEqual(box.read(copy("spillover-launch")), "old")
    }

    private func makeCopiesOfLauncher() throws { try box.write(".spillover/bin/spillover-launch", "old", mode: 0o755) }

    func testOnlyThePackagesProgramAndItsCopyLookForAnUpdate() throws {
        try install("2")
        try makeCopies("1")
        let other = try box.write("src/.build/debug/spillover", "dev", mode: 0o755)
        XCTAssertEqual(setup.packageDir(running: package.appendingPathComponent("spillover"), package: package), package)
        XCTAssertEqual(setup.packageDir(running: copy("spillover"), package: package), package)
        XCTAssertNil(setup.packageDir(running: other, package: package))
    }
}
