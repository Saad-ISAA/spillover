import Foundation
import XCTest

@testable import SpilloverCore

/// Start at login (XDG autostart) and the background refresher's unit files, only inside a
/// throwaway HOME; `systemctl` is a stand-in and every call goes to a recording runner.
final class LoginStartTests: XCTestCase {
    private func env(_ box: Sandbox, extra: [String: String] = [:]) -> SBEnvironment {
        var env = box.env
        env.processEnv = extra
        return env
    }

    func testThePackagedAppTurnsItOnTheFirstTimeOnly() throws {
        let box = try Sandbox()
        let start = LoginStart(env: env(box))
        XCTAssertFalse(start.isOn)
        let step = try XCTUnwrap(start.applyDefault(app: LoginStart.packagedApp))
        XCTAssertTrue(step.ok, step.detail)
        XCTAssertTrue(start.isOn)
        XCTAssertEqual(start.entryFile.path, box.home.appendingPathComponent(".config/autostart/spillover.desktop").path)
        let text = box.read(start.entryFile)
        XCTAssertTrue(text.contains("Exec=/usr/bin/spillover-desktop --hidden\n"))

        // Turned off by the person: the next first-run check leaves it off.
        XCTAssertTrue(start.set(false, app: LoginStart.packagedApp).ok)
        XCTAssertFalse(start.isOn)
        XCTAssertNil(start.applyDefault(app: LoginStart.packagedApp))
        XCTAssertFalse(FileManager.default.fileExists(atPath: start.entryFile.path))
    }

    func testACopyBuiltFromSourceIsNotTurnedOnByItself() throws {
        let box = try Sandbox()
        let start = LoginStart(env: env(box))
        XCTAssertNil(start.applyDefault(app: "/srv/example/src/target/release/spillover-desktop"))
        XCTAssertFalse(start.isOn)
        XCTAssertFalse(start.hasChoice)
        // It can still be turned on by hand.
        XCTAssertTrue(start.set(true, app: "/opt/my apps/spillover-desktop").ok)
        XCTAssertTrue(box.read(start.entryFile).contains(#"Exec="/opt/my apps/spillover-desktop" --hidden"#))
    }

    func testTheDesktopsOwnOffSwitchCounts() throws {
        let box = try Sandbox()
        let start = LoginStart(env: env(box))
        _ = start.set(true, app: LoginStart.packagedApp)
        try Data((box.read(start.entryFile) + "Hidden=true\n").utf8).write(to: start.entryFile)
        XCTAssertFalse(start.isOn)
    }

    func testAnEntryWrittenBySomeoneElseIsLeftAlone() throws {
        let box = try Sandbox()
        let start = LoginStart(env: env(box))
        try box.write(".config/autostart/spillover.desktop", "[Desktop Entry]\nExec=mine\n")
        XCTAssertFalse(start.set(true, app: LoginStart.packagedApp).ok)
        XCTAssertFalse(start.set(false, app: LoginStart.packagedApp).ok)
        XCTAssertEqual(box.read(start.entryFile), "[Desktop Entry]\nExec=mine\n")
        XCTAssertTrue(start.uninstall().isEmpty)
        XCTAssertEqual(box.read(start.entryFile), "[Desktop Entry]\nExec=mine\n")
    }

    func testUninstallRemovesTheEntryAndForgetsTheChoice() throws {
        let box = try Sandbox()
        let start = LoginStart(env: env(box))
        _ = start.applyDefault(app: LoginStart.packagedApp)
        XCTAssertTrue(start.uninstall().allSatisfy(\.ok))
        XCTAssertFalse(FileManager.default.fileExists(atPath: start.entryFile.path))
        XCTAssertFalse(start.hasChoice)
    }

    func testFollowsXDGConfigHome() throws {
        let box = try Sandbox()
        let xdg = box.root.appendingPathComponent("xdg").path
        XCTAssertEqual(LoginStart(env: env(box, extra: ["XDG_CONFIG_HOME": xdg])).autostartDir.path, xdg + "/autostart")
        XCTAssertEqual(
            LoginStart(env: env(box, extra: ["XDG_CONFIG_HOME": "rel"])).autostartDir.path,
            box.home.appendingPathComponent(".config/autostart").path)
    }

    func testExecQuoting() {
        XCTAssertEqual(LoginStart.execQuote("/usr/bin/spillover-desktop"), "/usr/bin/spillover-desktop")
        XCTAssertEqual(LoginStart.execQuote("/a b/$x"), #""/a b/\$x""#)
        XCTAssertEqual(LoginStart.execQuote("/50%/app"), #""/50%%/app""#)
    }

    // MARK: No secrets in the files Spillover installs

    /// Keys and tokens in the environment Spillover runs in never end up in a unit or entry.
    func testUnitAndAutostartFilesCarryNoSecrets() throws {
        let box = try Sandbox()
        let bin = box.root.appendingPathComponent("fakebin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: bin.appendingPathComponent("systemctl").path, withDestinationPath: "/usr/bin/true")
        let env = env(box, extra: [
            "PATH": bin.path, "ANTHROPIC_API_KEY": "sk-ant-api03-SECRET", "CLAUDE_CODE_OAUTH_TOKEN": "sk-ant-oat01-SECRET",
            "SPILLOVER_DELEGATE_KEY": "SECRETKEY",
        ])
        let timer = UsageTimer(env: env, runner: FakeRunner())
        XCTAssertTrue(timer.install().allSatisfy(\.ok))
        let start = LoginStart(env: env)
        XCTAssertTrue(start.set(true, app: LoginStart.packagedApp).ok)
        for file in [timer.serviceFile, timer.timerFile, start.entryFile] {
            let text = box.read(file)
            XCTAssertFalse(text.isEmpty, file.path)
            for bad in ["SECRET", "sk-ant", "Environment", "TOKEN", "KEY=", "@"] {
                XCTAssertFalse(text.contains(bad), "\(file.lastPathComponent) contains \(bad)")
            }
        }
    }

    // MARK: Background refresher updates

    func testAnEarlierTimerIsBroughtUpToDateAndNoneIsInstalledWhereThereWasNone() throws {
        let box = try Sandbox()
        let bin = box.root.appendingPathComponent("fakebin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: bin.appendingPathComponent("systemctl").path, withDestinationPath: "/usr/bin/true")
        let env = env(box, extra: ["PATH": bin.path])
        let runner = FakeRunner()
        let timer = UsageTimer(env: env, runner: runner)

        XCTAssertTrue(timer.refreshIfInstalled().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: timer.serviceFile.path))

        // What 0.1.30 wrote: a refresh every 15 minutes whether or not the app had refreshed.
        try box.write(".config/systemd/user/spillover-usage.service", "\(UsageTimer.marker)\n[Service]\nType=oneshot\nExecStart=\"/x/spillover\" usage --refresh\n")
        try box.write(".config/systemd/user/spillover-usage.timer", "\(UsageTimer.marker)\n[Timer]\nOnUnitActiveSec=15min\n")
        let steps = timer.refreshIfInstalled()
        XCTAssertTrue(steps.allSatisfy(\.ok), "\(steps)")
        XCTAssertTrue(box.read(timer.serviceFile).contains("usage --refresh --if-due --by background"))
        XCTAssertTrue(box.read(timer.timerFile).contains("OnUnitActiveSec=3min"))
        XCTAssertTrue(runner.calls.contains { $0.args == ["--user", "daemon-reload"] })
        // Only reload and enable: no other service is stopped or restarted.
        XCTAssertTrue(runner.calls.allSatisfy { $0.args == ["--user", "daemon-reload"] || $0.args == ["--user", "enable", "--now", UsageTimer.timerName] })

        // Already current: nothing is written or run again.
        let quiet = FakeRunner()
        XCTAssertTrue(UsageTimer(env: env, runner: quiet).refreshIfInstalled().isEmpty)
        XCTAssertTrue(quiet.calls.isEmpty)
    }
}
