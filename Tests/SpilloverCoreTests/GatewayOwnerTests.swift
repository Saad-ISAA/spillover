import Foundation
import XCTest

@testable import SpilloverCore

/// A gateway is stopped, replaced or used only by the home it belongs to. The process table, the
/// port, the service manager and the signals are made up, except where a test says it runs its own
/// stand-in processes.
final class GatewayOwnerTests: XCTestCase {
    /// This home, with a gateway ready to run, and another one whose gateway has the port.
    private final class Two {
        let box: Sandbox, other: Sandbox
        let d: Delegates, theirs: Delegates
        let runner = FakeRunner()
        var answers = true

        init(_ supervisor: Delegates.Supervisor = .none, tools: [String] = ["curl", "systemctl", "launchctl", "python3"]) throws {
            (box, other) = (try Sandbox(), try Sandbox())
            for t in tools { try box.fakeExecutable("tools/\(t)") }
            var env = box.env
            env.processEnv = ["PATH": box.home.appendingPathComponent("tools").path]
            d = Delegates(env: env, runner: runner, supervisor: supervisor)
            theirs = Delegates(env: other.env, runner: runner, supervisor: .none)
            try other.mkdir(".spillover/delegate")
            try d.addProvider(name: "acme", kind: .openai, baseURL: "https://api.acme.example/v1", models: ["alpha-1"])
            try d.setKey("acme", key: "pk-test-0123456789")
            try box.fakeExecutable(".spillover/delegate/venv/bin/litellm")
            try Data("\(Delegates.litellmVersion)\n".utf8).write(to: d.installStamp)
            runner.handler = { [unowned self] exe, args in
                if exe.hasSuffix("/curl") { return CommandResult(status: self.answers ? 0 : 7) }
                if args.contains("is-active") { return CommandResult(status: 3, stdout: "inactive\n") }
                if args.first == "print", args[1].contains(GatewayService.label) { return CommandResult(status: 1) }
                return CommandResult(status: 0)
            }
        }

        var log: String { box.read(d.logFile) }
        func record(launcher: Int32, pid: Int32?) throws {
            try JSONEncoder().encode(Delegates.GatewayRun(launcher: launcher, pid: pid, startedAt: 1)).write(to: d.runFile)
        }
    }

    private func assertTaken(_ error: Error, _ file: StaticString = #filePath, _ line: UInt = #line) {
        guard case .portTaken(let why)? = error as? Delegates.DelegateError else { return XCTFail("\(error)", file: file, line: line) }
        XCTAssertTrue(why.contains("another Spillover home's delegate gateway"), why, file: file, line: line)
        XCTAssertTrue(why.contains("left running"), why, file: file, line: line)
    }

    // MARK: Another home's gateway

    func testNoCallerStopsAnotherHomesGateway() throws {
        let callers: [(String, (Delegates) throws -> Void)] = [
            ("stop", { XCTAssertFalse($0.stopGateway()) }),
            ("start", { try $0.startGateway(wait: 0) }),
            ("restart", { try $0.restartGateway() }),
            ("set up", { try $0.setUpGateway() }),
            ("ensure", { XCTAssertNotNil($0.ensureGateway(wait: 0)) }),
            ("refresh", { XCTAssertFalse(try $0.refreshGatewayService()) }),
            ("uninstall", { XCTAssertFalse(try $0.uninstallGatewayService()) }),
            ("install again", {
                try Data("0.0.1\n".utf8).write(to: $0.installStamp)
                try? $0.installGateway()
            }),
            ("status", { XCTAssertFalse($0.gatewayStatus().answering) }),
            ("check", { XCTAssertFalse($0.checkGateway(model: "alpha-1").ok) }),
        ]
        for supervisor in [Delegates.Supervisor.none, .manager(.systemd), .manager(.launchd)] {
            for (name, call) in callers {
                for answers in [true, false] {
                    let two = try Two(supervisor)
                    two.answers = answers
                    two.runner.gateway(in: two.theirs.folder.path)
                    // Records of ours whose numbers went to the other home's processes.
                    two.runner.launcher(in: two.theirs.folder.path, pid: 4241)
                    try two.record(launcher: 4241, pid: 4242)
                    try Data("4242\n".utf8).write(to: two.d.pidFile)
                    do { try call(two.d) } catch { assertTaken(error) }
                    XCTAssertEqual(two.runner.signals, [], "\(name), \(supervisor)")
                    XCTAssertEqual(two.runner.processes.count, 2, name)
                    XCTAssertFalse(two.runner.calls.contains { $0.args.contains("stop") || $0.args.contains("bootout") }, name)
                }
            }
        }
    }

    func testNothingIsSentToAnotherHomesGatewayAndTheReasonIsPlain() throws {
        let two = try Two()
        two.runner.gateway(in: two.theirs.folder.path)
        XCTAssertThrowsError(try two.d.startGateway(wait: 0)) { assertTaken($0) }
        XCTAssertTrue(two.log.contains("[gateway] not started: Port \(Delegates.port) is taken by another Spillover home"), two.log)
        XCTAssertFalse(two.runner.calls.contains { $0.executable == two.d.venvPython.path }, "no launcher that could never get the port")

        let claude = try two.box.fakeExecutable("tools/claude")
        var env = two.d.env
        env.processEnv["SPILLOVER_REAL_CLAUDE"] = claude.path
        let d = Delegates(env: env, runner: two.runner, supervisor: .none)
        XCTAssertThrowsError(try d.delegate(.init(task: "t", directory: two.box.home.path))) { assertTaken($0) }
        XCTAssertFalse(two.runner.calls.contains { $0.executable == claude.path })
        guard case .claude(_, let why, "gateway-down") = d.openChat(tier: .quick, folder: "/p") else { return XCTFail() }
        XCTAssertTrue(why.contains("another Spillover home"), why)
        XCTAssertFalse(d.checkGateway(model: "alpha-1").ok)
        XCTAssertFalse(two.runner.calls.contains { $0.stdin != nil }, "the gateway's key went nowhere")

        XCTAssertFalse(d.stopGateway())
        XCTAssertTrue(two.log.contains("[gateway] left running: Port"))
        XCTAssertTrue(try XCTUnwrap(d.portNote()).contains(two.theirs.folder.path))
        XCTAssertEqual(d.gatewayStatus().serviceNote, d.portNote())
        XCTAssertEqual(two.runner.signals, [])
    }

    func testAnUnreadableOrAmbiguousOwnerIsLeftAlone() throws {
        let own = try Two().d.folder.path
        let gateway = [own + "/venv/bin/python", own + "/venv/bin/litellm", "--config", own + "/litellm.yaml"]
        let cases: [(String, uid_t, [String]?)] = [
            ("can't be read", getuid(), nil),
            ("another user's", getuid() + 1, gateway),
            ("no config", getuid(), Array(gateway.prefix(2))),
            ("config cut off", getuid(), Array(gateway.prefix(3))),
            ("a relative config", getuid(), Array(gateway.prefix(3)) + ["litellm.yaml"]),
            ("this home's virtualenv, another's config", getuid(), Array(gateway.prefix(3)) + ["/elsewhere/delegate/litellm.yaml"]),
            ("a folder that only starts the same", getuid(), Array(gateway.prefix(3)) + [own + "-2/litellm.yaml"]),
            ("an editor", getuid(), ["vim", own + "/litellm.yaml"]),
            ("a search for it", getuid(), ["grep", "litellm", "--config", own + "/litellm.yaml"]),
        ]
        for (name, uid, argv) in cases {
            let two = try Two()
            // The same command line, for this test's own folder.
            let mine = argv?.map { $0.replacingOccurrences(of: own, with: two.d.folder.path) }
            two.runner.processes[4242] = ProcessFacts(start: "1", uid: uid, argv: mine)
            two.runner.listening = [4242]
            try Data("4242\n".utf8).write(to: two.d.pidFile)
            XCTAssertFalse(two.d.stopGateway(), name)
            XCTAssertThrowsError(try two.d.startGateway(wait: 0), name) {
                guard case .portTaken? = $0 as? Delegates.DelegateError else { return XCTFail("\(name): \($0)") }
            }
            XCTAssertEqual(two.runner.signals, [], name)
        }
        // Somebody answers, but no process of this user's listens, or nobody can say who does.
        for listening in [[], nil] as [[Int32]?] {
            let two = try Two()
            two.runner.listening = listening
            XCTAssertThrowsError(try two.d.startGateway(wait: 0)) {
                guard case .portTaken? = $0 as? Delegates.DelegateError else { return XCTFail("\($0)") }
            }
        }
    }

    // MARK: This home's gateway

    func testOursIsStoppedHoweverTheFolderIsNamed() throws {
        let two = try Two()
        let link = two.box.home.appendingPathComponent("by-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: two.d.folder.deletingLastPathComponent())
        for folder in [two.d.folder.path, link.path + "/delegate"] {
            two.runner.listening = []
            two.runner.gateway(in: folder)
            XCTAssertNil(two.d.portNote())
            XCTAssertNil(try two.d.startGateway(wait: 0), "already up")
            XCTAssertTrue(two.d.stopGateway())
            XCTAssertEqual(two.runner.processes, [:])
        }
        XCTAssertEqual(two.runner.signals.map(\.force), [false, false])
    }

    func testWithoutLsofTheRecordedGatewayIsStillOurs() throws {
        let two = try Two()
        two.runner.gateway(in: two.d.folder.path)
        two.runner.launcher(in: two.d.folder.path, pid: 4241)
        try two.record(launcher: 4241, pid: 4242)
        two.runner.listening = nil
        XCTAssertNil(try two.d.startGateway(wait: 0))
        XCTAssertTrue(two.d.gatewayStatus().answering)
        XCTAssertTrue(two.d.stopGateway())
        // The launcher first: it would start the gateway again.
        XCTAssertEqual(two.runner.signals.map(\.pid), [4241, 4242])
    }

    func testTheForcedStopLooksAgain() throws {
        // It ignores the first signal; then it is killed only while the number is still its own.
        for reused in [false, true] {
            let two = try Two()
            two.runner.gateway(in: two.d.folder.path, start: "1")
            let theirs = two.theirs.folder.path
            two.runner.onSignal = { runner, signal in
                if signal.force { runner.processes[signal.pid] = nil }
                else if reused { runner.gateway(in: theirs, pid: signal.pid, start: "2", listens: false) }
            }
            var d = two.d
            d.patience = 0.4
            XCTAssertTrue(d.stopGateway())
            XCTAssertEqual(two.runner.signals.map(\.force), reused ? [false] : [false, true])
            XCTAssertEqual(two.runner.processes.count, reused ? 1 : 0)
        }
    }

    func testARecordedNumberThatWentToAnotherProgramIsNotTheGateway() throws {
        let two = try Two()
        two.answers = false
        for pid in [4241, 4242] as [Int32] { two.runner.processes[pid] = ProcessFacts(start: "9", uid: getuid(), argv: ["/usr/bin/editor"]) }
        try two.record(launcher: 4241, pid: 4242)
        try Data("4242\n".utf8).write(to: two.d.pidFile)
        XCTAssertFalse(two.d.gatewayStatus().running)
        XCTAssertFalse(two.d.stopGateway())
        XCTAssertEqual(two.runner.signals, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: two.d.pidFile.path))
        // Nor does it keep a new launcher from starting.
        XCTAssertThrowsError(try two.d.startGateway(wait: 0))
        XCTAssertTrue(two.runner.calls.contains { $0.executable == two.d.venvPython.path })
    }

    // MARK: Command lines

    func testCommandLinesOfEveryVersion() {
        let f = "/h/My Files/.spillover/delegate"
        let config = ["--config", f + "/litellm.yaml", "--host", "127.0.0.1", "--port", "34200"]
        let own: [([String], GatewayOwner.Part)] = [
            ([f + "/venv/bin/python", f + "/venv/bin/litellm"] + config, .gateway),
            // A framework Python on a Mac starts itself again under its own path.
            (["/Library/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python", f + "/venv/bin/litellm"] + config, .gateway),
            (["litellm"] + config, .gateway),
            ([f + "/venv/bin/python", f + "/gateway_launcher.py", "34200", "--rev", "1", "--by", "systemd"], .launcher),
            ([f + "/venv/bin/python", "-I", f + "/gateway_launcher.py", "34200"], .launcher),
        ]
        for (argv, part) in own {
            let found = GatewayOwner.folder(argv: argv)
            XCTAssertEqual(found?.folder, f)
            XCTAssertEqual(found?.part, part)
        }
        // The helper that starts the launcher names it too, and is gone a moment later.
        XCTAssertNil(GatewayOwner.folder(argv: ["python", "-I", "-c", "code", "python", f + "/gateway_launcher.py"]))
        XCTAssertNil(GatewayOwner.folder(argv: []))
    }

    // MARK: Real processes

    /// Real facts and real signals (to this test's own children), a made-up port.
    private struct RealHost: CommandRunning, GatewayHost {
        let system = SystemGatewayHost(runner: FakeRunner(), lsof: nil)
        let pid: Int32
        func facts(_ pid: Int32) -> ProcessFacts? { system.facts(pid) }
        func listeners(port: Int) -> [Int32]? { [pid].filter { system.facts($0)?.argv != nil } }
        func signal(_ pid: Int32, force: Bool) { system.signal(pid, force: force) }
        func run(_ e: String, _ a: [String], env: [String: String]?, timeout: TimeInterval, stdin: Data?, directory: URL?) -> CommandResult {
            CommandResult(status: 0)
        }
        func runInteractive(_ e: String, _ a: [String], env: [String: String]?) -> Int32 { 0 }
    }

    func testRealGatewayProcessesAreToldApart() throws {
        let pythons = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
        guard let python = pythons.first(where: {
            FileManager.default.isExecutableFile(atPath: $0) && SystemCommandRunner().run($0, ["-c", "print(1)"], env: nil, timeout: 20).succeeded
        }) else { throw XCTSkip("no python3 here") }
        let mine = try Sandbox(), other = try Sandbox()
        for ignoresTerm in [false, true] {
            // The 0.1.28 command line, without a launcher or a service.
            let script = "import signal, time\n" + (ignoresTerm ? "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n" : "")
                + "open(__file__ + '.ready', 'w').close()\ntime.sleep(120)\n"
            let program = try mine.write(".spillover/delegate/venv/bin/litellm", script)
            let config = try mine.write(".spillover/delegate/litellm.yaml", "")
            try? FileManager.default.removeItem(atPath: program.path + ".ready")
            let child = Process()
            child.executableURL = URL(fileURLWithPath: python)
            child.arguments = [program.path, "--config", config.path, "--host", "127.0.0.1", "--port", "1"]
            try child.run()
            defer { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }
            for _ in 0..<200 where !FileManager.default.fileExists(atPath: program.path + ".ready") { Thread.sleep(forTimeInterval: 0.05) }

            let host = RealHost(pid: child.processIdentifier)
            try other.mkdir(".spillover/delegate")
            let theirs = Delegates(env: other.env, runner: host, supervisor: .none)
            XCTAssertFalse(theirs.stopGateway())
            XCTAssertTrue(try XCTUnwrap(theirs.portNote()).contains("another Spillover home"))
            XCTAssertTrue(child.isRunning)

            var d = Delegates(env: mine.env, runner: host, supervisor: .none)
            d.patience = ignoresTerm ? 1 : 15
            XCTAssertTrue(d.stopGateway())
            child.waitUntilExit()
            XCTAssertEqual(child.terminationReason, .uncaughtSignal)
            XCTAssertEqual(child.terminationStatus, ignoresTerm ? SIGKILL : SIGTERM)
        }
    }

    // MARK: Tests stay off this machine

    func testATestRunCannotReachTheRealServicesPortOrProcesses() throws {
        XCTAssertTrue(SBEnvironment.isTestRun)
        let real = SystemCommandRunner()
        for tool in ["/usr/bin/systemctl", "/bin/launchctl", "/usr/sbin/lsof", "/usr/bin/lsof", "/usr/bin/pkill"] {
            XCTAssertTrue(real.run(tool, ["--version"], env: nil, timeout: 5).stderr.hasPrefix("refused in a test run"), tool)
            XCTAssertEqual(real.runInteractive(tool, ["--version"], env: nil), -1)
        }
        for address in ["127.0.0.1", "localhost"] {
            let result = real.run("/usr/bin/curl", ["-s", "http://\(address):\(Delegates.port)/health"], env: nil, timeout: 5)
            XCTAssertTrue(result.stderr.hasPrefix("refused in a test run"), address)
        }
        XCTAssertTrue(real.run("/usr/bin/python3", ["gateway_launcher.py", "\(Delegates.port)"], env: nil, timeout: 5).stderr.hasPrefix("refused"))
        // A stand-in in a temporary folder runs.
        let box = try Sandbox()
        XCTAssertTrue(real.run(try box.fakeExecutable("tools/systemctl").path, ["stop"], env: nil, timeout: 5).succeeded)
        // Outside a test run nothing is refused.
        XCTAssertNil(TestRunGuard.refusal("/usr/bin/systemctl", ["stop"], isTestRun: false))
        XCTAssertTrue(TestRunGuard.maySignal(getppid(), isTestRun: false))

        XCTAssertFalse(TestRunGuard.maySignal(getppid()))
        XCTAssertFalse(TestRunGuard.maySignal(1))
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["60"]
        try child.run()
        XCTAssertTrue(TestRunGuard.maySignal(child.processIdentifier))
        XCTAssertTrue(SessionControl.stopHelper(child.processIdentifier))
        child.waitUntilExit()
    }
}
