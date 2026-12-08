import Foundation
import XCTest

@testable import SpilloverCore

final class SessionScannerTests: XCTestCase {
    private func procArgs(exec: String, argv: [String], env: [String]) -> [UInt8] {
        var b: [UInt8] = []
        let argc = UInt32(argv.count)
        b += [UInt8(argc & 0xff), UInt8((argc >> 8) & 0xff), UInt8((argc >> 16) & 0xff), UInt8(argc >> 24)]
        b += Array(exec.utf8) + [0, 0, 0, 0]
        for a in argv { b += Array(a.utf8) + [0] }
        for e in env { b += Array(e.utf8) + [0] }
        b += [0]
        return b
    }

    func testParseKeepsOnlyTwoVariables() {
        let buf = procArgs(
            exec: "/x/claude", argv: ["/x/claude", "--resume", "a b"],
            env: ["HOME=/Users/example", "CLAUDE_CONFIG_DIR=/p/work", "SECRET_TOKEN=abc", "SPILLOVER_PROFILE=work"])
        let parsed = SessionScanner.parseProcArgs(buf)
        XCTAssertEqual(parsed.argv, ["/x/claude", "--resume", "a b"])
        XCTAssertEqual(parsed.env, ["CLAUDE_CONFIG_DIR": "/p/work", "SPILLOVER_PROFILE": "work"])
    }

    func testParseProcFilesKeepsOnlyTwoVariables() {
        let cmdline = Array("/x/claude\0--resume\0a b\0".utf8)
        let environ = Array("HOME=/home/example\0CLAUDE_CONFIG_DIR=/p/work\0SECRET_TOKEN=abc\0SPILLOVER_PROFILE=work\0".utf8)
        let parsed = SessionScanner.parseProcFiles(cmdline: cmdline, environ: environ)
        XCTAssertEqual(parsed.argv, ["/x/claude", "--resume", "a b"])
        XCTAssertEqual(parsed.env, ["CLAUDE_CONFIG_DIR": "/p/work", "SPILLOVER_PROFILE": "work"])
    }

    func testParseProcFilesKeepsEmptyArgumentsAndHandlesEmptyInput() {
        let parsed = SessionScanner.parseProcFiles(cmdline: Array("claude\0\0-p\0".utf8), environ: [])
        XCTAssertEqual(parsed.argv, ["claude", "", "-p"])
        XCTAssertEqual(parsed.env, [:])
        XCTAssertEqual(SessionScanner.parseProcFiles(cmdline: [], environ: []).argv, [])
        // A value containing "=" is kept whole.
        let env = SessionScanner.parseProcFiles(cmdline: [], environ: Array("CLAUDE_CONFIG_DIR=/a=b\0".utf8)).env
        XCTAssertEqual(env, ["CLAUDE_CONFIG_DIR": "/a=b"])
    }

    func testLinuxStartTimeCountsFieldsAfterTheCommandName() {
        // Field 2 (the command name) holds spaces and a ")" here; field 22 is 500 ticks.
        let fields = (3...30).map { $0 == 22 ? "500" : "0" }.joined(separator: " ")
        let stat = "1234 (we (ird) name) " + fields
        let started = SessionScanner.linuxStartTime(stat: stat, bootTime: 1_000_000, ticksPerSecond: 100)
        XCTAssertEqual(started, Date(timeIntervalSince1970: 1_000_005))
        XCTAssertNil(SessionScanner.linuxStartTime(stat: "1234 (x) R 1", bootTime: 0, ticksPerSecond: 100))
        XCTAssertNil(SessionScanner.linuxStartTime(stat: "garbage", bootTime: 0, ticksPerSecond: 100))
    }

    func testLinuxBootTime() {
        let procStat = "cpu  1 2 3\nintr 5\nbtime 1765000000\nprocesses 9\n"
        XCTAssertEqual(SessionScanner.linuxBootTime(procStat: procStat), 1_765_000_000)
        XCTAssertNil(SessionScanner.linuxBootTime(procStat: "cpu 1\n"))
    }

    func testParseHandlesTruncatedBuffers() {
        XCTAssertEqual(SessionScanner.parseProcArgs([]).argv, [])
        XCTAssertEqual(SessionScanner.parseProcArgs([1, 0, 0, 0]).argv, [])
    }

    func testAssessment() throws {
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let work = try service.profiles.create(displayName: "work")
        let personal = try service.profiles.create(displayName: "personal")
        let a = try box.mkdir("a")
        let b = try box.mkdir("b")
        let c = try box.mkdir("c")
        try service.assign(folder: a.path, to: work.id)
        try service.assign(folder: b.path, to: personal.id)

        let sessions = [
            RunningSession(pid: 1, executable: "claude", cwd: a.path, configDir: work.configDir, spilloverProfile: "work", startedAt: nil),
            // Folder b was moved to "personal" after this session started on "work".
            RunningSession(pid: 2, executable: "claude", cwd: b.path, configDir: work.configDir, spilloverProfile: "work", startedAt: nil),
            RunningSession(pid: 3, executable: "claude", cwd: c.path, configDir: nil, spilloverProfile: nil, startedAt: nil),
            RunningSession(pid: 4, executable: "claude", cwd: c.path, configDir: "/unknown/dir", spilloverProfile: nil, startedAt: nil),
        ]
        let states = SessionScanner(env: box.env).assess(sessions).map(\.state)
        XCTAssertEqual(states, [.matches, .stale(expected: personal.id), .matches, .unknownAccount])
    }

    func testHelpersAreNotChats() throws {
        XCTAssertFalse(SessionScanner.isChat(argv: ["--chrome-native-host"]))
        XCTAssertFalse(SessionScanner.isChat(argv: ["mcp", "serve"]))
        XCTAssertFalse(SessionScanner.isChat(argv: ["auth", "status", "--json"]))
        XCTAssertTrue(SessionScanner.isChat(argv: ["--output-format", "stream-json", "--resume=abc"]))
        XCTAssertTrue(SessionScanner.isChat(argv: []))

        // A run in a temporary folder keeps the account of the chat that started it.
        let box = try Sandbox()
        let tmp = try box.mkdir("tmp/plugin-run")
        var env = box.env
        env.temporaryFolders = [box.home.appendingPathComponent("tmp").path + "/"]
        let work = try ProfileStore(env: env).create(displayName: "work")
        let run = RunningSession(
            pid: 9, executable: "claude", cwd: tmp.path, configDir: work.configDir, spilloverProfile: nil, startedAt: nil)
        XCTAssertEqual(SessionScanner(env: env).assess([run]).map(\.state), [.background])
    }

    func testLiveScanOnlyReturnsClaudeProcessesOfThisUser() throws {
        // Smoke test against the real process table: must not crash and must only list "claude".
        let box = try Sandbox()
        for s in SessionScanner(env: box.env).scan() {
            XCTAssertTrue(SessionScanner.isClaudeExecutable(s.executable))
        }
    }

    #if os(Linux)
    func testLinuxScanReadsConfigDirAndFolderFromProc() throws {
        // A copy of `sleep` named `claude`, started in a folder with an account set.
        let box = try Sandbox()
        let bin = try box.mkdir("bin")
        let fake = bin.appendingPathComponent("claude")
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: fake.path)
        let folder = try box.mkdir("projects/app")
        let child = Process()
        child.executableURL = fake
        child.arguments = ["30"]
        child.currentDirectoryURL = folder
        child.environment = ["CLAUDE_CONFIG_DIR": "/p/work", "SECRET_TOKEN": "abc"]
        try child.run()
        defer { child.terminate(); child.waitUntilExit() }

        let session = try XCTUnwrap(SessionScanner.session(pid: child.processIdentifier))
        XCTAssertEqual(session.executable, fake.path)
        XCTAssertEqual(session.cwd, folder.path)
        XCTAssertEqual(session.configDir, "/p/work")
        XCTAssertNil(session.spilloverProfile)
        XCTAssertNotNil(session.startedAt)
        XCTAssertTrue(SessionScanner(env: box.env).scan().contains { $0.pid == child.processIdentifier })
    }
    #endif
}
