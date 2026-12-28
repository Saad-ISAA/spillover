import Foundation
import XCTest
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

@testable import SpilloverCore

/// The gateway's service on both systems (fake managers, temp homes) and its launcher (run for
/// real with a stand-in LiteLLM). Every key here is made up.
final class GatewayServiceTests: XCTestCase {
    private let providerKey = "pk-test-0123456789abcdefTOPSECRET"
    private let kinds: [GatewayService.Kind] = [.systemd, .launchd]

    // MARK: A fake machine

    /// What the fake service manager and the fake port do.
    private final class Machine: @unchecked Sendable {
        let lock = NSLock()
        private var _up = false
        private var _loaded = false
        /// Starting the service brings the port up.
        var comesUp = true
        var available = true
        /// How often launchd refuses a bootstrap first.
        var refusals = 0
        var upDuringInstall = true
        /// Whose process table and port, and the folder its service's gateway runs from.
        var port: (FakeRunner, String)?
        static let pid: Int32 = 777_001
        var up: Bool {
            get { lock.withLock { _up } }
            set {
                lock.withLock { _up = newValue }
                // The service's own gateway, unless a test put something else on the port.
                guard let (runner, folder) = port, runner.processes[Self.pid] != nil || runner.listening?.isEmpty != false else { return }
                runner.processes[Self.pid] = nil
                runner.listening = []
                if newValue { runner.gateway(in: folder, pid: Self.pid) }
            }
        }
        var loaded: Bool {
            get { lock.withLock { _loaded } }
            set { lock.withLock { _loaded = newValue } }
        }

        func answer(_ exe: String, _ args: [String]) -> CommandResult {
            let no = CommandResult(status: 1, stderr: "no")
            if exe.hasSuffix("/curl") { return CommandResult(status: up ? 0 : 7) }
            if exe.hasSuffix("/systemctl") {
                guard available else { return no }
                switch args.dropFirst().first {
                case "start": (loaded, up) = (true, comesUp)
                case "stop": (loaded, up) = (false, false)
                case "is-active": return CommandResult(status: loaded ? 0 : 3, stdout: loaded ? "active\n" : "inactive\n")
                default: break
                }
                return CommandResult(status: 0)
            }
            if exe.hasSuffix("/launchctl") {
                guard available else { return no }
                switch args.first {
                case "print": return args[1].contains(GatewayService.label) && !loaded ? no : CommandResult(status: 0)
                case "bootstrap":
                    if refusals > 0 {
                        refusals -= 1
                        return CommandResult(status: 5, stderr: "Bootstrap failed: 5: Input/output error")
                    }
                    (loaded, up) = (true, comesUp)
                case "bootout": (loaded, up) = (false, false)
                default: break
                }
                return CommandResult(status: 0)
            }
            return CommandResult(status: 0)
        }
    }

    private func setup(_ kind: GatewayService.Kind) throws -> (Sandbox, Delegates, FakeRunner, Machine) {
        let box = try Sandbox()
        for t in ["curl", "python3", "systemctl", "launchctl"] { try box.fakeExecutable("tools/\(t)") }
        var env = box.env
        env.processEnv = ["PATH": box.home.appendingPathComponent("tools").path]
        let machine = Machine()
        let runner = FakeRunner()
        runner.handler = { machine.answer($0, $1) }
        let d = Delegates(env: env, runner: runner, supervisor: .manager(kind))
        machine.port = (runner, d.folder.path)
        try d.addProvider(name: "acme", kind: .openai, baseURL: "https://api.acme.example/v1", models: ["alpha-1"])
        try d.setKey("acme", key: providerKey)
        try markInstalled(d)
        return (box, d, runner, machine)
    }

    private func markInstalled(_ d: Delegates) throws {
        try FileManager.default.createDirectory(at: d.litellmBinary.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: d.litellmBinary.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        try Data("\(Delegates.litellmVersion)\n".utf8).write(to: d.installStamp)
    }

    private func managerCalls(_ runner: FakeRunner) -> [String] {
        runner.calls.filter { $0.executable.hasSuffix("ctl") }.map { $0.args.filter { $0 != "--user" }.joined(separator: " ") }
            .filter { !$0.hasPrefix("show") && !$0.hasPrefix("is-active") && !$0.hasPrefix("print") }
    }

    // MARK: Definitions

    func testUnitRestartsAlwaysAndHoldsNoKey() throws {
        let (box, d, _, _) = try setup(.systemd)
        let s = try XCTUnwrap(d.service)
        XCTAssertEqual(s.file.path, box.home.path + "/.config/systemd/user/spillover-gateway.service")
        let lines = s.definition.split(separator: "\n").map(String.init)
        for wanted in ["Restart=always", "RestartSec=2", "StartLimitIntervalSec=0", "WantedBy=default.target", "UMask=0077"] {
            XCTAssertTrue(lines.contains(wanted), wanted)
        }
        XCTAssertTrue(lines.contains("ExecStart=\"\(d.venvPython.path)\" \"\(d.launcherFile.path)\" \"\(Delegates.port)\" \"--rev\" \"\(GatewayLauncher.revision)\" \"--by\" \"systemd\""))
        try d.startGateway()
        XCTAssertFalse(box.read(s.file).contains(providerKey))
        XCTAssertFalse(box.read(s.file).contains("Environment"))
        XCTAssertFalse(box.read(s.file).contains("sk-spillover-"))
    }

    func testLaunchAgentIsAValidPlistThatKeepsTheGatewayAliveAndHoldsNoKey() throws {
        let (box, d, _, _) = try setup(.launchd)
        let s = try XCTUnwrap(d.service)
        XCTAssertEqual(s.file.path, box.home.path + "/Library/LaunchAgents/app.spillover.gateway.plist")
        try d.startGateway()
        let text = box.read(s.file)
        let plist = try XCTUnwrap(try PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil) as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, "app.spillover.gateway")
        XCTAssertEqual(plist["KeepAlive"] as? Bool, true)
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["ThrottleInterval"] as? Int, 5)
        XCTAssertEqual(
            plist["ProgramArguments"] as? [String],
            [d.venvPython.path, d.launcherFile.path, "\(Delegates.port)", "--rev", "\(GatewayLauncher.revision)", "--by", "launchd"])
        XCTAssertNil(plist["EnvironmentVariables"])
        XCTAssertFalse(text.contains(providerKey))
        XCTAssertFalse(text.contains("sk-spillover-"))
    }

    /// Changed the launcher or a definition? Raise `GatewayLauncher.revision` (or installed
    /// services keep running the old one), then put the new digest here.
    func testTheRevisionCoversTheLauncherAndTheDefinitions() throws {
        var text = GatewayLauncher.script
        for kind in kinds {
            let s = GatewayService(
                kind: kind, env: SBEnvironment(home: URL(fileURLWithPath: "/h")), runner: FakeRunner(), manager: "/m", python: "/p", launcher: "/l",
                port: 1)
            text += s.definition
        }
        let digest = SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual("\(GatewayLauncher.revision) \(digest)", "2 813b3c25946a")
    }

    // MARK: Start, stop, uninstall

    func testStartInstallsTheServiceOnceAndStopAndUninstallDriveIt() throws {
        for kind in kinds {
            let (box, d, runner, machine) = try setup(kind)
            let gui = "gui/\(getuid())", agent = "gui/\(getuid())/app.spillover.gateway"
            try d.startGateway()
            let file = try XCTUnwrap(d.service).file
            XCTAssertEqual(managerCalls(runner), kind == .systemd
                ? ["daemon-reload", "enable spillover-gateway.service", "start spillover-gateway.service"]
                : ["enable \(agent)", "bootstrap \(gui) \(file.path)"], kind.rawValue)
            XCTAssertEqual(box.read(d.launcherFile), GatewayLauncher.script)
            XCTAssertEqual(d.gatewayStatus().service, kind.rawValue)
            XCTAssertNil(d.gatewayStatus().serviceNote)

            // Up and current: the manager is not even asked.
            var before = runner.calls.count
            XCTAssertNil(try d.startGateway())
            XCTAssertEqual(runner.calls.dropFirst(before).filter { $0.executable.hasSuffix("ctl") }.count, 0)

            before = managerCalls(runner).count
            XCTAssertTrue(d.stopGateway())
            XCTAssertEqual(Array(managerCalls(runner).dropFirst(before)), kind == .systemd ? ["stop spillover-gateway.service"] : ["bootout \(agent)"])
            XCTAssertFalse(machine.up)
            XCTAssertFalse(FileManager.default.fileExists(atPath: d.stopReasonFile.path))
            XCTAssertFalse(d.stopGateway(), "nothing runs any more")

            try d.startGateway()
            XCTAssertTrue(try d.uninstallGatewayService())
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            XCTAssertFalse(machine.loaded)
            XCTAssertTrue(d.isInstalled, "LiteLLM stays")
            XCTAssertFalse(try d.uninstallGatewayService())
        }
    }

    func testLaunchdMayRefuseABootstrapForAMoment() throws {
        let (box, d, runner, machine) = try setup(.launchd)
        defer { withExtendedLifetime(box) {} }
        machine.refusals = 2
        try d.startGateway()
        XCTAssertEqual(managerCalls(runner).filter { $0.hasPrefix("bootstrap") }.count, 3)
    }

    func testSomeoneElsesFileIsNeverReplaced() throws {
        for kind in kinds {
            let (box, d, _, _) = try setup(kind)
            let file = try XCTUnwrap(d.service).file
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("mine\n".utf8).write(to: file)
            XCTAssertThrowsError(try d.startGateway())
            XCTAssertFalse(try d.uninstallGatewayService())
            XCTAssertEqual(box.read(file), "mine\n")
        }
    }

    func testWithoutAUserSessionTheGatewayStartsDetachedAndStatusSaysSo() throws {
        let (box, d, runner, machine) = try setup(.systemd)
        defer { withExtendedLifetime(box) {} }
        machine.available = false
        runner.handler = { exe, args in
            if exe == d.venvPython.path { machine.up = true }
            return machine.answer(exe, args)
        }
        try d.startGateway()
        XCTAssertTrue(runner.calls.contains { $0.executable == d.venvPython.path })
        XCTAssertFalse(try XCTUnwrap(d.service).isInstalled)
        XCTAssertNil(d.gatewayStatus().service)
        XCTAssertTrue(try XCTUnwrap(d.gatewayStatus().serviceNote).contains("detached"))
    }

    func testOnlyTheLoginsOwnHomeGetsAService() throws {
        let (box, d, _, _) = try setup(.systemd)
        XCTAssertNil(Delegates(env: d.env, runner: d.runner).service, "a temp home")
        let home = URL(fileURLWithPath: String(cString: getpwuid(getuid())!.pointee.pw_dir), isDirectory: true)
        XCTAssertTrue(SBEnvironment(home: home).isTheLoginsOwn)
        XCTAssertFalse(SBEnvironment(home: home, appRoot: box.home).isTheLoginsOwn)
    }

    // MARK: Migration and updates

    func testARunningDetachedGatewayIsHandedOverToTheServiceOnce() throws {
        for kind in kinds {
            let (box, d, runner, machine) = try setup(kind)
            // As earlier versions left it: a process, gateway.pid and an answering port.
            runner.gateway(in: d.folder.path, pid: 4242)
            try Data("4242\n".utf8).write(to: d.pidFile)
            machine.up = true
            runner.onSignal = { $0.processes[$1.pid] = nil; $0.listening = [] }

            try d.startGateway()
            XCTAssertEqual(runner.signals, [.init(pid: 4242, force: false)])
            XCTAssertTrue(machine.loaded)
            XCTAssertFalse(FileManager.default.fileExists(atPath: d.pidFile.path))
            XCTAssertTrue(box.read(d.logFile).contains("[gateway] hand-over: stopped the gateway that ran without a service; \(kind.rawValue)"))

            let count = managerCalls(runner).count
            try d.startGateway()
            XCTAssertEqual(managerCalls(runner).count, count, "once")
        }
    }

    func testAHandOverThatFailsLeavesTheRunningGatewayAlone() throws {
        let (box, d, _, machine) = try setup(.systemd)
        machine.up = true
        let file = try XCTUnwrap(d.service).file
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine\n".utf8).write(to: file)
        XCTAssertNil(try d.startGateway())
        XCTAssertTrue(machine.up)
        XCTAssertTrue(box.read(d.logFile).contains("could not take over"))
    }

    func testAnUpdateRestartsAnOlderServiceAndLeavesANewerOne() throws {
        for kind in kinds {
            let (box, d, runner, machine) = try setup(kind)
            try d.startGateway()
            let file = try XCTUnwrap(d.service).file
            let now = box.read(file)
            func with(revision: Int) -> String {
                kind == .systemd
                    ? now.replacingOccurrences(of: "\"--rev\" \"\(GatewayLauncher.revision)\"", with: "\"--rev\" \"\(revision)\"")
                    : now.replacingOccurrences(
                        of: "<string>--rev</string>\n        <string>\(GatewayLauncher.revision)</string>",
                        with: "<string>--rev</string>\n        <string>\(revision)</string>")
            }
            try Data(with(revision: GatewayLauncher.revision - 1).utf8).write(to: file)
            try Data("old".utf8).write(to: d.launcherFile)
            let before = managerCalls(runner).count
            XCTAssertTrue(try d.refreshGatewayService())
            XCTAssertTrue(managerCalls(runner).dropFirst(before).contains { $0.hasPrefix(kind == .systemd ? "stop" : "bootout") })
            XCTAssertEqual(box.read(file), now)
            XCTAssertEqual(box.read(d.launcherFile), GatewayLauncher.script)
            XCTAssertTrue(machine.up)
            XCTAssertFalse(try d.refreshGatewayService())

            let newer = with(revision: GatewayLauncher.revision + 1)
            XCTAssertNotEqual(newer, now)
            try Data(newer.utf8).write(to: file)
            XCTAssertFalse(try d.refreshGatewayService())
            try d.startGateway()
            XCTAssertEqual(box.read(file), newer)
        }
    }

    func testInstallingLiteLLMAgainStopsTheServiceFirstAndStartsItAfter() throws {
        for kind in kinds {
            let (box, d, runner, machine) = try setup(kind)
            defer { withExtendedLifetime(box) {} }
            try d.startGateway()
            try Data("0.0.1\n".utf8).write(to: d.installStamp)
            let binary = d.litellmBinary.path
            let before = runner.calls.count
            runner.handler = { exe, args in
                if args.contains("venv") { machine.upDuringInstall = machine.up }
                if args.contains("pip") { FileManager.default.createFile(atPath: binary, contents: Data(), attributes: [.posixPermissions: 0o755]) }
                return machine.answer(exe, args)
            }
            try d.installGateway()
            XCTAssertFalse(machine.upDuringInstall)
            XCTAssertTrue(machine.up)
            let order = runner.calls.dropFirst(before).map { $0.args.joined(separator: " ") }
            let stop = try XCTUnwrap(order.firstIndex { $0.contains(kind == .systemd ? "stop spillover" : "bootout") })
            let pip = try XCTUnwrap(order.firstIndex { $0.contains("pip install") })
            let start = try XCTUnwrap(order.lastIndex { $0.contains(kind == .systemd ? "start spillover" : "bootstrap") })
            XCTAssertTrue(stop < pip && pip < start)
        }
    }

    // MARK: The shim

    func testTheShimStartsTheGatewayForATierFoldersChatAndLogsAFallback() throws {
        for comesUp in [true, false] {
            let box = try Sandbox()
            for t in ["curl"] { try box.fakeExecutable("tools/\(t)") }
            let claude = try box.fakeExecutable("tools/claude")
            var env = box.env
            env.processEnv = ["PATH": box.home.appendingPathComponent("tools").path, "SPILLOVER_REAL_CLAUDE": claude.path]
            let machine = Machine()
            let runner = FakeRunner()
            let d = Delegates(env: env, runner: runner)
            machine.port = (runner, d.folder.path)
            runner.handler = { exe, args in
                if exe == d.venvPython.path {
                    guard comesUp else { return CommandResult(status: 1, stderr: "broken \(self.providerKey)") }
                    machine.up = true
                }
                return machine.answer(exe, args)
            }
            try d.addProvider(name: "acme", kind: .openai, baseURL: "https://api.acme.example/v1", models: ["alpha-1"])
            try d.setTier(.quick, models: ["alpha-1"], claude: .haiku)
            try d.setKey("acme", key: providerKey)
            try markInstalled(d)
            let folder = try box.mkdir("project")
            try FolderModels(env: env).set(folder: folder.path, to: .tier(.quick))

            guard case .exec(let plan, _) = LaunchPlanner(env: env, runner: runner).plan(
                LaunchRequest(mode: .shellShim, cwd: folder.path, args: [], environment: env.processEnv))
            else { return XCTFail() }
            let launch = try XCTUnwrap(LaunchLog(env: env).tail(1).first)
            if comesUp {
                XCTAssertEqual(plan.extraArgs.last, "--model=alpha-1")
                XCTAssertTrue(plan.environment.values.contains("http://127.0.0.1:\(Delegates.port)"))
                XCTAssertFalse(launch.contains("gateway-down"))
                XCTAssertFalse(box.read(d.logFile).contains("fallback"))
            } else {
                XCTAssertEqual(plan.extraArgs.last, "--model=haiku")
                XCTAssertTrue(launch.contains("+gateway-down"))
                let log = box.read(d.logFile)
                XCTAssertTrue(log.contains("/project started on Claude's haiku instead, because"), log)
                XCTAssertTrue(log.contains("broken"), log)
                XCTAssertFalse(log.contains(providerKey))
                XCTAssertEqual(SafeFS.permissions(of: d.logFile), 0o600)
            }
        }
    }

    func testTheShimsWaitIsBounded() throws {
        let (box, d, _, machine) = try setup(.systemd)
        defer { withExtendedLifetime(box) {} }
        machine.comesUp = false
        let began = Date()
        let why = try XCTUnwrap(d.ensureGateway(wait: 1))
        XCTAssertLessThan(Date().timeIntervalSince(began), 10)
        XCTAssertTrue(why.contains("no answer after 1s"), why)
    }

    // MARK: The launcher, run for real

    /// Stands in for LiteLLM: answers the health check, prints its key, and stops answering while
    /// a file named `hang` is beside it.
    private static let standIn = """
        #!/usr/bin/env python3
        import http.server, os, sys, time
        here = os.path.dirname(os.path.abspath(__file__))
        print("key is", os.environ.get("ACME_API_KEY"), flush=True)
        print("argv", sys.argv[1:], flush=True)
        class H(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                while os.path.exists(os.path.join(here, "hang")):
                    time.sleep(0.1)
                self.send_response(200); self.end_headers()
            def log_message(self, *a):
                print('INFO: "GET /health/liveliness HTTP/1.1" 200 OK', flush=True)
        class S(http.server.ThreadingHTTPServer):
            daemon_threads = True
        S(("127.0.0.1", int(sys.argv[sys.argv.index("--port") + 1])), H).serve_forever()
        """

    private final class Rig {
        let box: Sandbox
        let d: Delegates
        let python: String
        let port: Int
        var launcher: Process?

        init(_ box: Sandbox, _ d: Delegates, python: String) {
            (self.box, self.d, self.python) = (box, d, python)
            port = Self.freePort()
        }

        /// A port nothing listens on: the system picks one for a socket bound to port 0, which is
        /// then closed and handed to the launcher. A random pick could land on a port in use.
        static func freePort() -> Int {
            let fd = Sockets.socket()
            precondition(fd >= 0, "socket: \(errno)")
            defer { Sockets.close(fd) }
            var addr = sockaddr_in()
            #if canImport(Darwin)
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            #endif
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bound = withUnsafeMutablePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr -> Bool in
                    Sockets.bind(fd, ptr, len) && Sockets.getsockname(fd, ptr, &len)
                }
            }
            precondition(bound, "bind: \(errno)")
            return Int(UInt16(bigEndian: addr.sin_port))
        }

        /// The C socket calls, named by their module: inside a type, Swift can take `bind` and
        /// the like for methods of the same name (Apple's Swift does for `bind`).
        enum Sockets {
            #if canImport(Darwin)
            static func socket() -> Int32 { Darwin.socket(AF_INET, SOCK_STREAM, 0) }
            static func close(_ fd: Int32) { _ = Darwin.close(fd) }
            static func bind(_ fd: Int32, _ a: UnsafePointer<sockaddr>, _ len: socklen_t) -> Bool { Darwin.bind(fd, a, len) == 0 }
            static func getsockname(_ fd: Int32, _ a: UnsafeMutablePointer<sockaddr>, _ len: inout socklen_t) -> Bool {
                Darwin.getsockname(fd, a, &len) == 0
            }
            #else
            static func socket() -> Int32 { Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0) }
            static func close(_ fd: Int32) { _ = Glibc.close(fd) }
            static func bind(_ fd: Int32, _ a: UnsafePointer<sockaddr>, _ len: socklen_t) -> Bool { Glibc.bind(fd, a, len) == 0 }
            static func getsockname(_ fd: Int32, _ a: UnsafeMutablePointer<sockaddr>, _ len: inout socklen_t) -> Bool {
                Glibc.getsockname(fd, a, &len) == 0
            }
            #endif
        }

        func start(_ extra: [String] = []) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: python)
            p.arguments = [d.launcherFile.path, "\(port)", "--rev", "7", "--by", "test", "--backoff", "0.1", "--poll", "0.2", "--misses", "2"] + extra
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            launcher = p
        }

        var log: String { box.read(d.logFile) }
        var state: Delegates.GatewayRun? {
            (try? Data(contentsOf: d.runFile)).flatMap { try? JSONDecoder().decode(Delegates.GatewayRun.self, from: $0) }
        }

        func until(_ what: String, seconds: Double = 20, _ test: () -> Bool) throws {
            let end = Date().addingTimeInterval(seconds)
            while !test() {
                guard Date() < end else { throw Failed(what: what, log: log) }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }

        func count(_ text: String) -> Int { log.components(separatedBy: text).count - 1 }

        struct Failed: Error { let what: String, log: String }

        deinit {
            if let p = launcher, p.isRunning {
                p.terminate()
                p.waitUntilExit()
            }
        }
    }

    private func rig() throws -> Rig {
        let candidates = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
        guard let python = candidates.first(where: {
            FileManager.default.isExecutableFile(atPath: $0) && SystemCommandRunner().run($0, ["-c", "print(1)"], env: nil, timeout: 20).succeeded
        }) else { throw XCTSkip("no python3 here") }
        let (box, d, _, _) = try setup(.systemd)
        try Data(Self.standIn.replacingOccurrences(of: "/usr/bin/env python3", with: python).utf8).write(to: d.litellmBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: d.litellmBinary.path)
        try Data(GatewayLauncher.script.utf8).write(to: d.launcherFile)
        return Rig(box, d, python: python)
    }

    func testTheLauncherStartsTheGatewayWithKeysThatShowNowhereAndLogsItsStop() throws {
        let r = try rig()
        try Data("an earlier run\n".utf8).write(to: r.d.logFile)
        try r.start()
        try r.until("up") { r.log.contains("up: answering") }
        XCTAssertTrue(r.log.hasPrefix("an earlier run\n"), "appended")
        XCTAssertTrue(r.log.contains("key is [redacted]"), "the gateway got its key, the log did not")
        XCTAssertFalse(r.log.contains(providerKey))
        XCTAssertFalse(r.log.contains("GET /health"), "health checks are not logged")
        let pid = try XCTUnwrap(r.state?.pid)
        let args = SystemCommandRunner().run("/bin/ps", ["-ww", "-o", "command=", "-p", "\(pid)", "-p", "\(r.launcher!.processIdentifier)"], env: nil, timeout: 10)
        XCTAssertTrue(args.stdout.contains("litellm"))
        XCTAssertFalse(args.stdout.contains(providerKey))
        XCTAssertFalse(r.box.read(r.d.runFile).contains(providerKey))
        XCTAssertEqual(SafeFS.permissions(of: r.d.logFile), 0o600)
        XCTAssertEqual(SafeFS.permissions(of: r.d.runFile), 0o600)

        // Asked by Spillover: the reason it left is in the log. Not a restart.
        try Data("asked: stop".utf8).write(to: r.d.stopReasonFile)
        r.launcher!.terminate()
        r.launcher!.waitUntilExit()
        XCTAssertEqual(r.launcher!.terminationStatus, 0)
        XCTAssertTrue(r.log.contains("[gateway] stop: asked: stop\n"))
        XCTAssertTrue(r.log.contains("exit: gateway pid \(pid), killed by SIGTERM (exit code 143)"))
        XCTAssertTrue(r.log.contains("launcher exit: pid \(r.launcher!.processIdentifier), exit code 0"))
        XCTAssertEqual(r.state?.stopped, true)
        XCTAssertFalse(SessionControl.isRunning(pid))
        try FileManager.default.removeItem(at: r.d.stopReasonFile)
        try r.start()
        try r.until("up again") { r.count("up: answering") == 2 }
        XCTAssertNil(r.state?.lastRestart)

        // A SIGTERM nobody announced is named as such, and counts as a restart.
        r.launcher!.terminate()
        r.launcher!.waitUntilExit()
        XCTAssertTrue(r.log.contains("stop: SIGTERM from outside Spillover"))
        try r.start()
        try r.until("up a third time") { r.count("up: answering") == 3 }
        XCTAssertTrue(try XCTUnwrap(r.state?.lastRestart?.reason).contains("SIGTERM from outside"))
    }

    func testAKilledGatewayComesBackAndTheLogSaysWhy() throws {
        let r = try rig()
        try r.start()
        try r.until("up") { r.log.contains("up: answering") }
        let first = try XCTUnwrap(r.state?.pid)
        kill(first, SIGKILL)
        try r.until("back") { r.count("up: answering") == 2 }
        XCTAssertTrue(r.log.contains("exit: gateway pid \(first), killed by SIGKILL (exit code 137)"))
        XCTAssertTrue(r.log.contains("restart: in 0.1s, because the gateway ended: killed by SIGKILL"))
        let second = try XCTUnwrap(r.state?.pid)
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(r.state?.restarts, 1)
        XCTAssertTrue(try XCTUnwrap(r.state?.lastRestart?.reason).contains("SIGKILL"))

        // The launcher itself is killed: the next one stops what it left and notes it.
        kill(r.launcher!.processIdentifier, SIGKILL)
        r.launcher!.waitUntilExit()
        try r.start()
        try r.until("up under a new launcher") { r.count("up: answering") == 3 }
        XCTAssertTrue(r.log.contains("was killed or the machine went down"))
        XCTAssertFalse(SessionControl.isRunning(second))
    }

    func testAGatewayThatStopsAnsweringIsRestarted() throws {
        let r = try rig()
        // Its checks wait 5 seconds for an answer, so two misses take about ten.
        try r.start()
        try r.until("up") { r.log.contains("up: answering") }
        let first = try XCTUnwrap(r.state?.pid)
        let hang = r.d.litellmBinary.deletingLastPathComponent().appendingPathComponent("hang")
        try Data().write(to: hang)
        try r.until("noticed", seconds: 30) { r.log.contains("stop: gateway pid \(first), because the port stopped answering while the process was alive") }
        try FileManager.default.removeItem(at: hang)
        try r.until("back") { r.count("up: answering") == 2 }
        XCTAssertTrue(r.log.contains("health: no answer on port \(r.port) (1 of 2), pid \(first) is alive"))
        XCTAssertNotEqual(r.state?.pid, first)
        XCTAssertTrue(try XCTUnwrap(r.state?.lastRestart?.reason).contains("stopped answering"))
    }

    func testRestartsBackOffAndKeysOthersCanReadAreRefused() throws {
        let r = try rig()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: r.d.keysFile.path)
        try r.start()
        try r.until("three waits") { r.log.contains("restart: in 0.4s") }
        XCTAssertTrue(r.log.contains("keys.env is not private to this user"))
        XCTAssertTrue(r.log.contains("restart: in 0.1s"))
        XCTAssertTrue(r.log.contains("restart: in 0.2s"))
        XCTAssertFalse(r.log.contains("start: gateway pid"))
        // Put right, it starts by itself.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: r.d.keysFile.path)
        try r.until("up") { r.log.contains("up: answering") }
    }

    func testTheLogIsRotatedAtItsCap() throws {
        let r = try rig()
        try Data(String(repeating: "x", count: 3000).utf8).write(to: r.d.logFile)
        try r.start(["--log-size", "3000"])
        try r.until("up") { r.log.contains("up: answering") }
        let kept = URL(fileURLWithPath: r.d.logFile.path + ".1")
        XCTAssertTrue(r.box.read(kept).hasPrefix("xxx"))
        XCTAssertLessThanOrEqual(r.log.utf8.count, 3000)
        XCTAssertEqual(SafeFS.permissions(of: r.d.logFile), 0o600)
    }
}
