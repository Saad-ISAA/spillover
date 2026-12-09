import Foundation
import XCTest

@testable import SpilloverCore

/// `spillover-launch --account-shell <id> [folder]`: what the launcher starts.
final class AccountShellTests: XCTestCase {
    func testIsolatedAccountGetsItsConfigFolder() throws {
        let box = try Sandbox(processEnv: ["SHELL": "/bin/zsh", "PATH": "/usr/bin"])
        let work = try ProfileStore(env: box.env).create(displayName: "Work")
        let folder = try box.mkdir("Code/api").path

        let plan = try AccountShell(env: box.env).plan([work.id, folder])
        XCTAssertEqual(plan.executable, "/bin/zsh")
        XCTAssertEqual(plan.arguments, ["-l"])
        XCTAssertEqual(plan.directory, folder)
        XCTAssertEqual(plan.environment[ProfileEnvironment.configDirKey], work.configDir)
        XCTAssertEqual(plan.environment[ProfileEnvironment.profileKey], work.id)
        XCTAssertEqual(plan.environment["PWD"], folder)
        XCTAssertEqual(plan.environment["PATH"], "/usr/bin", "the rest of the environment is kept")
    }

    func testDefaultAccountRemovesTheConfigVariable() throws {
        // The default profile must have the variable unset, never pointed at ~/.claude.
        let box = try Sandbox(processEnv: [ProfileEnvironment.configDirKey: "/somewhere/else"])
        let plan = try AccountShell(env: box.env).plan(["default"])
        XCTAssertNil(plan.environment[ProfileEnvironment.configDirKey])
        XCTAssertEqual(plan.environment[ProfileEnvironment.profileKey], "default")
        XCTAssertEqual(plan.directory, box.home.path, "home when no folder is given")
        XCTAssertEqual(plan.executable, "/bin/sh", "no SHELL: the POSIX shell")
    }

    func testRelativeShellIsNotTrusted() throws {
        let box = try Sandbox(processEnv: ["SHELL": "zsh"])
        XCTAssertEqual(try AccountShell(env: box.env).plan(["default"]).executable, "/bin/sh")
    }

    func testArgumentErrors() throws {
        let box = try Sandbox()
        let file = try box.write("notes.txt", "x").path
        let shell = AccountShell(env: box.env)
        XCTAssertThrowsError(try shell.plan([])) { XCTAssertEqual($0 as? AccountShell.Failure, .usage) }
        XCTAssertThrowsError(try shell.plan(["default", box.home.path, "extra"])) {
            XCTAssertEqual($0 as? AccountShell.Failure, .usage)
        }
        XCTAssertThrowsError(try shell.plan(["nope"])) { XCTAssertEqual($0 as? AccountShell.Failure, .unknownProfile("nope")) }
        XCTAssertThrowsError(try shell.plan(["default", "/no/such/folder"])) {
            XCTAssertEqual($0 as? AccountShell.Failure, .notAFolder("/no/such/folder"))
        }
        XCTAssertThrowsError(try shell.plan(["default", file])) { XCTAssertEqual($0 as? AccountShell.Failure, .notAFolder(file)) }
        XCTAssertThrowsError(try shell.plan(["default", "relative/folder"])) {
            XCTAssertEqual($0 as? AccountShell.Failure, .notAFolder("relative/folder"))
        }
    }
}
