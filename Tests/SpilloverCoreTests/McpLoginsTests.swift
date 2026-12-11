import Foundation
import XCTest

@testable import SpilloverCore

final class McpLoginsTests: XCTestCase {
    /// A sandbox with a fake Node (and npm next to it, which "installs" the bridge) and Claude.
    private func setup(normalSetup: [String: Any] = [:]) throws -> (Sandbox, SBEnvironment, FakeRunner) {
        let box = try Sandbox()
        let node = try box.fakeExecutable("tools/node")
        _ = try box.fakeExecutable("tools/npm")
        let claude = try box.fakeExecutable("tools/claude")
        try box.mkdir(".spillover")
        var env = box.env
        env.processEnv = ["PATH": node.deletingLastPathComponent().path, "SPILLOVER_REAL_CLAUDE": claude.path]
        let state = try JSONSerialization.data(withJSONObject: ["mcpServers": normalSetup])
        try box.write(".claude.json", String(data: state, encoding: .utf8)!)
        let runner = FakeRunner()
        let bridge = McpLogins(env: env).bridgeFolder.appendingPathComponent("node_modules/mcp-remote/dist")
        runner.handler = { exe, args in
            if exe.hasSuffix("/npm") {
                try? FileManager.default.createDirectory(at: bridge, withIntermediateDirectories: true)
                for f in ["proxy.js", "client.js"] { FileManager.default.createFile(atPath: bridge.appendingPathComponent(f).path, contents: Data()) }
            }
            return CommandResult(status: 0)
        }
        return (box, env, runner)
    }

    private func signIn(_ logins: McpLogins, _ name: String, _ url: String) throws {
        let dir = logins.signInFolder(name).appendingPathComponent("mcp-remote-v1")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dir.appendingPathComponent("\(McpLogins.hash(url))_tokens.json").path, contents: Data("{}".utf8))
    }

    func testRules() {
        XCTAssertTrue(McpLogins.isName("team-ai_2"))
        XCTAssertFalse(McpLogins.isName("bad name"))
        XCTAssertFalse(McpLogins.isName(""))
        XCTAssertTrue(McpLogins.isAddress("https://mcp.example.com/mcp"))
        XCTAssertTrue(McpLogins.isAddress("http://localhost:8080/mcp"))
        XCTAssertFalse(McpLogins.isAddress("http://example.com/mcp"))
        XCTAssertFalse(McpLogins.isAddress("not a url"))
        XCTAssertEqual(McpLogins.display("https://u:p@example.com/mcp?key=secret#x"), "https://example.com/mcp")
        XCTAssertEqual(McpLogins.hash("abc"), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(McpLogins.nextPort(after: []), 34110)
        XCTAssertEqual(McpLogins.nextPort(after: [.init(name: "a", url: "https://a", port: 34110)]), 34111)
    }

    func testOnlyHttpServersWithoutHeadersCanSignInThroughSpillover() {
        XCTAssertEqual(McpLogins.eligibleURL(["type": "http", "url": "https://a.example/mcp"]), "https://a.example/mcp")
        XCTAssertEqual(McpLogins.eligibleURL(["type": "sse", "url": "https://a.example/sse"]), "https://a.example/sse")
        XCTAssertNil(McpLogins.eligibleURL(["type": "http", "url": "https://a.example/mcp", "headers": ["Authorization": "x"]]))
        XCTAssertNil(McpLogins.eligibleURL(["type": "stdio", "command": "node"]))
    }

    func testSharingMovesAServerOutOfTheNormalSetup() throws {
        let (box, env, runner) = try setup(normalSetup: [
            "notes": ["type": "http", "url": "https://mcp.example.com/mcp"],
            "keyed": ["type": "http", "url": "https://k.example/mcp", "headers": ["X-Key": "secret"]],
            "local": ["type": "stdio", "command": "x"],
        ])
        defer { withExtendedLifetime(box) {} }
        let logins = McpLogins(env: env, runner: runner)
        XCTAssertEqual(logins.candidates().map(\.name), ["notes"])
        XCTAssertThrowsError(try logins.share("keyed"))
        XCTAssertThrowsError(try logins.add(name: "notes", url: "https://other.example/mcp"))

        let s = try logins.share("notes")
        XCTAssertEqual(s.port, 34110)
        XCTAssertTrue(runner.calls.contains { $0.args.contains("--ignore-scripts") && $0.args.contains("mcp-remote@\(McpLogins.bridgeVersion)") })
        XCTAssertTrue(runner.calls.contains { $0.args == ["mcp", "remove", "notes", "-s", "user"] })
        XCTAssertNil(runner.calls.first { $0.args.first == "mcp" }?.env?["CLAUDE_CONFIG_DIR"], "the normal setup is Claude's own folder")
        XCTAssertEqual(logins.status().map(\.signedIn), [false])
    }

    func testChatsGetOnlySignedInServersAndEveryAccountGetsThem() throws {
        let (box, env, runner) = try setup()
        let logins = McpLogins(env: env, runner: runner)
        try logins.add(name: "notes", url: "https://mcp.example.com/mcp")
        try logins.add(name: "other", url: "https://other.example/mcp")
        XCTAssertNil(logins.chatConfig(), "nothing is signed in yet")

        try signIn(logins, "notes", "https://mcp.example.com/mcp")
        try logins.sync()
        let config = try XCTUnwrap(logins.chatConfig())
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as! [String: [String: [String: Any]]]
        XCTAssertEqual(Array(obj["mcpServers"]!.keys), ["notes"])
        let entry = obj["mcpServers"]!["notes"]!
        XCTAssertEqual(entry["type"] as? String, "stdio")
        XCTAssertEqual((entry["args"] as? [String])?.suffix(2), ["https://mcp.example.com/mcp", "34110"])
        XCTAssertEqual((entry["env"] as? [String: String])?["MCP_REMOTE_CONFIG_DIR"], logins.signInFolder("notes").path)

        // A chat on a routed account and one in an unassigned folder both get it.
        let service = AppService(env: env)
        let work = try service.profiles.create(displayName: "work")
        let project = try box.mkdir("p")
        try service.assign(folder: project.path, to: work.id)
        for cwd in [project.path, box.home.path] {
            let decision = LaunchPlanner(env: env).plan(LaunchRequest(mode: .shellShim, cwd: cwd, args: [], environment: env.processEnv))
            guard case .exec(let plan, _) = decision else { return XCTFail("\(decision)") }
            XCTAssertTrue(plan.extraArgs.contains("--mcp-config=\(config.path)"), cwd)
        }
        // Not when the launch picks its own MCP configuration, nor for a bypass.
        let own = LaunchPlanner(env: env).plan(LaunchRequest(mode: .shellShim, cwd: project.path, args: ["--strict-mcp-config"], environment: env.processEnv))
        guard case .exec(let ownPlan, _) = own else { return XCTFail() }
        XCTAssertFalse(ownPlan.extraArgs.contains { $0.hasPrefix("--mcp-config") })
        var bypassEnv = env.processEnv
        bypassEnv["SPILLOVER_BYPASS"] = "1"
        guard case .exec(let bypassPlan, _) = LaunchPlanner(env: env).plan(LaunchRequest(mode: .shellShim, cwd: project.path, args: [], environment: bypassEnv)) else { return XCTFail() }
        XCTAssertFalse(bypassPlan.extraArgs.contains { $0.hasPrefix("--mcp-config") })

        // Logging out takes it away from chats; removing forgets the server.
        try logins.logout("notes")
        XCTAssertNil(logins.chatConfig())
        try logins.remove("other")
        XCTAssertEqual(logins.servers().map(\.name), ["notes"])
        XCTAssertEqual(StateReport.build(env: env, sessions: []).mcpLogins.servers.map(\.name), ["notes"])
    }

    func testLoginRunsTheBridgeWithTheSharedFolder() throws {
        let (box, env, runner) = try setup()
        defer { withExtendedLifetime(box) {} }
        let logins = McpLogins(env: env, runner: runner)
        try logins.add(name: "notes", url: "https://mcp.example.com/mcp")
        _ = try logins.login("notes", deviceCode: true)
        let call = try XCTUnwrap(runner.calls.last)
        XCTAssertTrue(call.executable.hasSuffix("/node"))
        XCTAssertEqual(Array(call.args.suffix(3)), ["https://mcp.example.com/mcp", "34110", "--device-code"])
        XCTAssertTrue(call.args.first?.hasSuffix("dist/client.js") == true)
        XCTAssertEqual(call.env?["MCP_REMOTE_CONFIG_DIR"], logins.signInFolder("notes").path)
    }

    func testOneServerCanHoldSeveralSignIns() throws {
        let (box, env, runner) = try setup()
        defer { withExtendedLifetime(box) {} }
        let logins = McpLogins(env: env, runner: runner)
        let url = "https://mcp.example.com/mcp"
        try logins.add(name: "cloud-work", url: url)
        try logins.add(name: "cloud-home", url: url)
        XCTAssertEqual(logins.servers().map(\.port), [34110, 34111])
        try signIn(logins, "cloud-work", url)
        try logins.sync()
        XCTAssertEqual(logins.status().map(\.signedIn), [true, false], "each entry is its own sign-in")
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: logins.configFile)) as! [String: [String: Any]]
        XCTAssertEqual(Array(obj["mcpServers"]!.keys), ["cloud-work"])
    }

    func testRenamingKeepsTheSignIn() throws {
        let (box, env, runner) = try setup()
        defer { withExtendedLifetime(box) {} }
        let logins = McpLogins(env: env, runner: runner)
        let url = "https://mcp.example.com/mcp"
        try logins.add(name: "cloud", url: url)
        try signIn(logins, "cloud", url)
        try logins.rename("cloud", to: "cloud-work")
        XCTAssertEqual(logins.status().map(\.name), ["cloud-work"])
        XCTAssertEqual(logins.status().map(\.signedIn), [true])
        XCTAssertFalse(FileManager.default.fileExists(atPath: logins.signInFolder("cloud").path))
        XCTAssertThrowsError(try logins.rename("cloud-work", to: "bad name"))
        XCTAssertThrowsError(try logins.rename("missing", to: "x"))
        try logins.add(name: "other", url: url)
        XCTAssertThrowsError(try logins.rename("other", to: "cloud-work"), "names stay unique")
    }

    func testASignInFromBeforeEntriesHadFoldersIsKept() throws {
        let (box, env, runner) = try setup()
        defer { withExtendedLifetime(box) {} }
        let logins = McpLogins(env: env, runner: runner)
        let url = "https://mcp.example.com/mcp"
        try logins.add(name: "notes", url: url)
        // 0.1.19 kept sign-ins in auth/mcp-remote-v1 itself.
        let shared = logins.authFolder.appendingPathComponent("mcp-remote-v1")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        for f in ["tokens.json", "client_info.json"] {
            FileManager.default.createFile(atPath: shared.appendingPathComponent("\(McpLogins.hash(url))_\(f)").path, contents: Data("{}".utf8))
        }
        try logins.sync()
        XCTAssertEqual(logins.status().map(\.signedIn), [true])
        XCTAssertTrue(FileManager.default.fileExists(atPath: logins.signInFolder("notes").appendingPathComponent("mcp-remote-v1/\(McpLogins.hash(url))_client_info.json").path))
        XCTAssertNotNil(logins.chatConfig())
    }
}
