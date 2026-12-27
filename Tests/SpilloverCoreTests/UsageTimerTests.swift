import Foundation
import XCTest

@testable import SpilloverCore

/// The systemd user timer is written and removed only inside a sandboxed HOME; `systemctl` is a
/// fake on a sandboxed PATH and every call goes to a recording runner, so nothing reaches the
/// real systemd.
final class UsageTimerTests: XCTestCase {
    private func makeEnv(_ box: Sandbox, extra: [String: String] = [:], withSystemctl: Bool = true) throws -> SBEnvironment {
        let bin = box.root.appendingPathComponent("fakebin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let tool = bin.appendingPathComponent("systemctl")
        if withSystemctl {
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: tool)
            try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: tool.path)
        } else if FileManager.default.fileExists(atPath: tool.path) {
            // The sandbox may already hold one from an earlier step of the same test.
            try FileManager.default.removeItem(at: tool)
        }
        var processEnv = ["PATH": bin.path]
        processEnv.merge(extra) { _, new in new }
        return SBEnvironment(home: box.home, processEnv: processEnv, caseInsensitivePaths: false)
    }

    func testServiceRunsTheInstalledCLIOnce() {
        let text = UsageTimer.serviceText(cli: "/srv/example/.spillover/bin/spillover")
        XCTAssertTrue(text.hasPrefix(UsageTimer.marker))
        XCTAssertTrue(text.contains("Type=oneshot"))
        // The fallback: it skips when the app (or anyone) refreshed within the cadence.
        XCTAssertTrue(text.contains("ExecStart=\"/srv/example/.spillover/bin/spillover\" usage --refresh --if-due --by background\n"))
    }

    func testTimerInterval() {
        let text = UsageTimer.timerText(minutes: 20)
        XCTAssertTrue(text.hasPrefix(UsageTimer.marker))
        XCTAssertTrue(text.contains("OnUnitActiveSec=20min"))
        XCTAssertTrue(text.contains("WantedBy=timers.target"))
        XCTAssertTrue(UsageTimer.timerText(minutes: 0).contains("OnUnitActiveSec=1min"))
    }

    func testExecQuoteEscapesSpecifiersQuotesAndBackslashes() {
        XCTAssertEqual(UsageTimer.execQuote("/a b/c"), "\"/a b/c\"")
        XCTAssertEqual(UsageTimer.execQuote("/x%h/\"q\"\\"), "\"/x%%h/\\\"q\\\"\\\\\"")
    }

    func testUnitDirFollowsXDGConfigHome() throws {
        let box = try Sandbox()
        XCTAssertEqual(
            UsageTimer(env: try makeEnv(box)).unitDir.path,
            box.home.appendingPathComponent(".config/systemd/user").path)
        let xdg = box.root.appendingPathComponent("xdg").path
        XCTAssertEqual(
            UsageTimer(env: try makeEnv(box, extra: ["XDG_CONFIG_HOME": xdg])).unitDir.path,
            xdg + "/systemd/user")
        // A relative value is ignored, as the XDG spec requires.
        XCTAssertEqual(
            UsageTimer(env: try makeEnv(box, extra: ["XDG_CONFIG_HOME": "rel"])).unitDir.path,
            box.home.appendingPathComponent(".config/systemd/user").path)
    }

    func testInstallWritesBothFilesAndEnablesTheTimer() throws {
        let box = try Sandbox()
        let env = try makeEnv(box)
        let runner = FakeRunner()
        let timer = UsageTimer(env: env, runner: runner)
        let steps = timer.install()
        XCTAssertTrue(steps.allSatisfy(\.ok), "\(steps)")
        XCTAssertTrue(timer.isInstalled)
        XCTAssertTrue(box.read(timer.serviceFile).contains(env.paths.binDir.appendingPathComponent("spillover").path))
        XCTAssertEqual(runner.calls.map(\.args), [
            ["--user", "daemon-reload"],
            ["--user", "enable", "--now", UsageTimer.timerName],
        ])
        XCTAssertTrue(runner.calls.allSatisfy { $0.executable.hasPrefix(box.root.path) })

        // Installing again replaces our own files.
        XCTAssertTrue(timer.install(minutes: 30).allSatisfy(\.ok))
        XCTAssertTrue(box.read(timer.timerFile).contains("OnUnitActiveSec=30min"))
    }

    func testInstallLeavesSomeoneElsesUnitAlone() throws {
        let box = try Sandbox()
        let runner = FakeRunner()
        let timer = UsageTimer(env: try makeEnv(box), runner: runner)
        try box.write(".config/systemd/user/\(UsageTimer.timerName)", "[Timer]\nOnCalendar=daily\n")
        let steps = timer.install()
        XCTAssertEqual(steps.map(\.ok), [false])
        XCTAssertEqual(box.read(timer.timerFile), "[Timer]\nOnCalendar=daily\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: timer.serviceFile.path))
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testInstallWithoutSystemctlWritesFilesAndSaysHowToEnable() throws {
        let box = try Sandbox()
        let runner = FakeRunner()
        let timer = UsageTimer(env: try makeEnv(box, withSystemctl: false), runner: runner)
        let steps = timer.install()
        XCTAssertTrue(timer.isInstalled)
        XCTAssertEqual(steps.last?.ok, false)
        XCTAssertTrue(steps.last?.detail.contains("systemctl --user enable --now") ?? false)
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testUninstallDisablesAndRemovesOnlyOurFiles() throws {
        let box = try Sandbox()
        let runner = FakeRunner()
        let timer = UsageTimer(env: try makeEnv(box), runner: runner)
        _ = timer.install()
        let other = try box.write(".config/systemd/user/other.service", "[Service]\n")
        let before = runner.calls.count

        let steps = timer.uninstall()
        XCTAssertTrue(steps.allSatisfy(\.ok), "\(steps)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: timer.serviceFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: timer.timerFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        XCTAssertEqual(runner.calls.dropFirst(before).map(\.args), [
            ["--user", "disable", "--now", UsageTimer.timerName],
            ["--user", "daemon-reload"],
        ])
        // Nothing of ours left: a second uninstall does nothing.
        XCTAssertEqual(timer.uninstall(), [])
    }

    func testUninstallKeepsTheFilesWhenTheTimerCannotBeDisabled() throws {
        let box = try Sandbox()
        let runner = FakeRunner()
        let timer = UsageTimer(env: try makeEnv(box), runner: runner)
        _ = timer.install()
        runner.handler = { _, args in
            args.contains("disable") ? CommandResult(status: 1, stderr: "no bus") : CommandResult(status: 0)
        }
        let steps = timer.uninstall()
        XCTAssertEqual(steps.map(\.ok), [false, false])
        XCTAssertTrue(timer.isInstalled)
    }

    func testUninstallWithoutSystemctlKeepsTheFiles() throws {
        let box = try Sandbox()
        _ = UsageTimer(env: try makeEnv(box), runner: FakeRunner()).install()
        let timer = UsageTimer(env: try makeEnv(box, withSystemctl: false), runner: FakeRunner())
        XCTAssertEqual(timer.uninstall().map(\.ok), [false])
        XCTAssertTrue(timer.isInstalled)
    }

    func testUninstallKeepsAForeignFileWithOurName() throws {
        let box = try Sandbox()
        let runner = FakeRunner()
        let timer = UsageTimer(env: try makeEnv(box), runner: runner)
        try box.write(".config/systemd/user/\(UsageTimer.serviceName)", "[Service]\nExecStart=/bin/true\n")
        XCTAssertEqual(timer.uninstall(), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: timer.serviceFile.path))
        XCTAssertTrue(runner.calls.isEmpty)
    }
}
