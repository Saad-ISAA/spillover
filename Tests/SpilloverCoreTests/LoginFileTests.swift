import Foundation
import XCTest

@testable import SpilloverCore

/// Linux keeps each login in `<config dir>/.credentials.json`. These tests only ever write
/// placeholder text into sandboxed files; the check itself looks at size, never at contents.
final class CredentialFileTests: XCTestCase {
    func testDefaultProfileUsesTheDotClaudeFolder() throws {
        let box = try Sandbox()
        let url = CredentialFile.url(for: Profile.builtInDefault(), paths: box.env.paths)
        XCTAssertEqual(url.path, box.home.appendingPathComponent(".claude/.credentials.json").path)
    }

    func testOtherProfilesUseTheirConfigFolder() throws {
        let box = try Sandbox()
        let p = Profile(id: "work", displayName: "Work", configDir: "/x/work")
        XCTAssertEqual(CredentialFile.url(for: p, paths: box.env.paths).path, "/x/work/.credentials.json")
    }

    func testLoginExistsOnlyForANonEmptyRegularFile() throws {
        let box = try Sandbox()
        let missing = box.home.appendingPathComponent("a/.credentials.json")
        XCTAssertFalse(CredentialFile.loginExists(at: missing))

        let empty = try box.write("b/.credentials.json", "")
        XCTAssertFalse(CredentialFile.loginExists(at: empty))

        let folder = try box.mkdir("c/.credentials.json")
        XCTAssertFalse(CredentialFile.loginExists(at: folder))

        let present = try box.write("d/.credentials.json", "placeholder", mode: 0o600)
        XCTAssertTrue(CredentialFile.loginExists(at: present))
    }

    func testDoctorLoginChecks() throws {
        let box = try Sandbox()
        let doctor = Doctor(env: box.env, keychain: nil)
        let work = Profile(id: "work", displayName: "Work", configDir: box.home.appendingPathComponent("w").path)
        let profiles = [Profile.builtInDefault(), work]

        let none = doctor.loginFileChecks(profiles: profiles)
        XCTAssertEqual(none.map(\.id), ["login.\(Profile.defaultID)", "login.work"])
        XCTAssertTrue(none.allSatisfy { $0.status == .warning })

        try box.write(".claude/.credentials.json", "placeholder", mode: 0o600)
        try box.write("w/.credentials.json", "placeholder", mode: 0o600)
        let all = doctor.loginFileChecks(profiles: profiles)
        XCTAssertEqual(all.map(\.id), ["logins"])
        XCTAssertEqual(all.first?.status, .ok)
    }
}

/// Linux keeps editor settings under the XDG config folder.
final class LinuxConfigHomeTests: XCTestCase {
    func testXDGConfigHomeWhenAbsoluteElseDotConfig() {
        let home = URL(fileURLWithPath: "/home/example", isDirectory: true)
        XCTAssertEqual(SBEnvironment.linuxConfigHome(env: [:], home: home).path, "/home/example/.config")
        XCTAssertEqual(SBEnvironment.linuxConfigHome(env: ["XDG_CONFIG_HOME": "/cfg"], home: home).path, "/cfg")
        XCTAssertEqual(SBEnvironment.linuxConfigHome(env: ["XDG_CONFIG_HOME": "rel"], home: home).path, "/home/example/.config")
        XCTAssertEqual(
            Editor.code.settingsFile(env: SBEnvironment(home: home, appSupport: SBEnvironment.linuxConfigHome(env: [:], home: home))).path,
            "/home/example/.config/Code/User/settings.json")
    }
}

#if os(Linux)
final class LinuxEditorOpenTests: XCTestCase {
    func testOpenRunsTheEditorsLauncherFromPATH() throws {
        let box = try Sandbox()
        let bin = try box.mkdir("bin")
        try box.fakeExecutable("bin/cursor")
        let runner = FakeRunner()
        let env = SBEnvironment(home: box.home, processEnv: ["PATH": "relative:\(bin.path)"], caseInsensitivePaths: false)
        try AppService(env: env, runner: runner).open(folder: "/p/app", in: .cursor)
        XCTAssertEqual(runner.calls.map(\.executable), [bin.appendingPathComponent("cursor").path])
        XCTAssertEqual(runner.calls.map(\.args), [["/p/app"]])
        XCTAssertThrowsError(try AppService(env: env, runner: runner).open(folder: "/p/app", in: .code))
    }

    func testTerminalWindowsAreRefusedOnLinux() throws {
        let box = try Sandbox()
        let runner = FakeRunner()
        XCTAssertThrowsError(try TerminalLauncher(env: box.env, runner: runner).openLogin(
            profile: .builtInDefault(), claudePath: "/bin/claude"))
        XCTAssertTrue(runner.calls.isEmpty)
    }
}
#endif
