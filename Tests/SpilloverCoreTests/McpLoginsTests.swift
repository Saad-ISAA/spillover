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
        XCTAssertEqual(logins.candidates().map(\.name), ["keyed", "notes"])
        XCTAssertEqual(logins.candidates().map(\.token), [true, false])
        XCTAssertThrowsError(try logins.share("local"), "a stdio server can't be shared")
        XCTAssertThrowsError(try logins.add(name: "notes", url: "https://other.example/mcp"))

        let s = try logins.share("notes")
        XCTAssertEqual(s.port, 34110)
        XCTAssertTrue(runner.calls.contains { $0.args.contains("--ignore-scripts") && $0.args.contains("mcp-remote@\(McpLogins.bridgeVersion)") })
        XCTAssertTrue(runner.calls.contains { $0.args == ["mcp", "remove", "-s", "user", "--", "notes"] })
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

    func testTokensAreSentAsBearer() {
        XCTAssertEqual(McpLogins.bearer(" abc\n"), "Bearer abc")
        XCTAssertEqual(McpLogins.bearer("Bearer abc"), "Bearer abc")
        XCTAssertEqual(McpLogins.candidateId(url: "https://a", headers: ["X": "1"]), McpLogins.candidateId(url: "https://a", headers: ["X": "1"]))
        XCTAssertNotEqual(McpLogins.candidateId(url: "https://a", headers: ["X": "1"]), McpLogins.candidateId(url: "https://a", headers: ["X": "2"]))
    }

    func testATokenEntryGoesToChatsDirectlyAndNeedsNoSignIn() throws {
        let (box, env, runner) = try setup()
        defer { withExtendedLifetime(box) {} }
        let logins = McpLogins(env: env, runner: runner)
        try logins.add(name: "team-a", url: "https://t.example/mcp", token: "tok-1")
        XCTAssertFalse(runner.calls.contains { $0.executable.hasSuffix("/npm") }, "a token entry needs no bridge")
        XCTAssertEqual(logins.status().map(\.signedIn), [true])
        XCTAssertEqual(logins.status().map(\.token), [true])
        XCTAssertThrowsError(try logins.login("team-a"))
        XCTAssertThrowsError(try logins.logout("team-a"))

        let config = try XCTUnwrap(logins.chatConfig())
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as! [String: [String: [String: Any]]]
        let entry = try XCTUnwrap(obj["mcpServers"]?["team-a"])
        XCTAssertEqual(entry["type"] as? String, "http")
        XCTAssertEqual(entry["url"] as? String, "https://t.example/mcp")
        XCTAssertEqual(entry["headers"] as? [String: String], ["Authorization": "Bearer tok-1"])
        let mode = try FileManager.default.attributesOfItem(atPath: config.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600, "the configuration holds the token")

        // The status the apps show never carries the token.
        let shown = String(decoding: try JSONEncoder().encode(logins.status()), as: UTF8.self)
        XCTAssertFalse(shown.contains("tok-1"))

        try logins.rename("team-a", to: "team-b")
        XCTAssertEqual(logins.servers().first?.headers, ["Authorization": "Bearer tok-1"], "renaming keeps the token")
    }

    func testAServerSetUpInSeveralAccountsAndFoldersMovesInOnce() throws {
        let token = ["Authorization": "Bearer tok-2"]
        let (box, env, runner) = try setup(normalSetup: ["brand": ["type": "http", "url": "https://t.example/mcp", "headers": token]])
        defer { withExtendedLifetime(box) {} }
        let service = AppService(env: env)
        let work = try service.profiles.create(displayName: "work")
        let project = try box.mkdir("site")
        let gone = box.home.appendingPathComponent("gone").path
        let state: [String: Any] = ["projects": [
            project.path: ["mcpServers": ["brand-site": ["type": "http", "url": "https://t.example/mcp", "headers": token]]],
            gone: ["mcpServers": ["other": ["type": "http", "url": "https://t.example/mcp", "headers": ["Authorization": "Bearer tok-3"]]]],
        ]]
        let file = AccountUsageFetcher(env: env).stateFile(for: work)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: state).write(to: file)

        let logins = McpLogins(env: env, runner: runner)
        let candidates = logins.candidates()
        XCTAssertEqual(candidates.count, 2, "the same token in two places is one candidate")
        let brand = try XCTUnwrap(candidates.first { $0.name == "brand" })
        XCTAssertEqual(brand.places.count, 2)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(candidates), as: UTF8.self).contains("tok-"))

        let s = try logins.share(brand.id, as: "brand-main")
        XCTAssertEqual(s.name, "brand-main")
        let removes = runner.calls.filter { $0.args.first == "mcp" }
        XCTAssertEqual(removes.map(\.args), [["mcp", "remove", "-s", "user", "--", "brand"], ["mcp", "remove", "-s", "local", "--", "brand-site"]])
        XCTAssertNil(removes[0].env?["CLAUDE_CONFIG_DIR"])
        XCTAssertNotNil(removes[1].env?["CLAUDE_CONFIG_DIR"], "removed as the account it was set up in")
        XCTAssertEqual(removes[1].directory?.path, project.path)
        XCTAssertEqual(logins.candidates().map(\.name), ["other"], "once in, it is no longer offered")

        // A folder that no longer exists can't be cleaned up: the entry is still added, and it says so.
        let other = try XCTUnwrap(logins.candidates().first)
        XCTAssertThrowsError(try logins.share(other.id, as: "brand-other"))
        XCTAssertTrue(logins.servers().contains { $0.name == "brand-other" })
    }

    func testTokenEntriesMoveToAnotherMachine() throws {
        let (box, env, runner) = try setup()
        defer { withExtendedLifetime(box) {} }
        let logins = McpLogins(env: env, runner: runner)
        try logins.add(name: "team-a", url: "https://t.example/mcp", token: "tok-4")
        try logins.add(name: "signs-in", url: "https://s.example/mcp")
        let data = try logins.exportServers([])
        XCTAssertThrowsError(try logins.exportServers(["signs-in"]), "only token entries move")

        let (box2, env2, runner2) = try setup()
        defer { withExtendedLifetime(box2) {} }
        let there = McpLogins(env: env2, runner: runner2)
        XCTAssertEqual(try there.importServers(data), ["team-a"])
        XCTAssertEqual(try there.importServers(data), [], "importing again adds nothing")
        XCTAssertEqual(there.servers().first?.headers, ["Authorization": "Bearer tok-4"])
        XCTAssertThrowsError(try there.importServers(Data("{}".utf8)))
    }

    func testEachFolderGetsOnlyItsServers() throws {
        let (box, env, runner) = try setup()
        defer { withExtendedLifetime(box) {} }
        let logins = McpLogins(env: env, runner: runner)
        try logins.add(name: "team-a", url: "https://a.example/mcp", token: "t1")
        try logins.add(name: "team-b", url: "https://b.example/mcp", token: "t2")
        let site = try box.mkdir("site").path, inner = try box.mkdir("site/inner").path, other = try box.mkdir("other").path

        // Default: every folder gets every server, through the shared file.
        XCTAssertEqual(logins.chatConfig(for: other), logins.configFile)

        // team-b only where a folder turns it on.
        try logins.setEverywhere("team-b", false)
        XCTAssertEqual(logins.serverNames(for: other), ["team-a"])
        try logins.setFolder(site, on: ["team-b"], off: ["team-a"])
        XCTAssertEqual(logins.serverNames(for: site), ["team-b"])
        XCTAssertEqual(logins.serverNames(for: inner), ["team-b"], "subfolders follow their parent")
        XCTAssertEqual(logins.serverNames(for: other), ["team-a"])

        let config = try XCTUnwrap(logins.chatConfig(for: inner))
        XCTAssertNotEqual(config, logins.configFile)
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as! [String: [String: Any]]
        XCTAssertEqual(Array(obj["mcpServers"]!.keys), ["team-b"])
        let shared = try JSONSerialization.jsonObject(with: Data(contentsOf: logins.configFile)) as! [String: [String: Any]]
        XCTAssertEqual(Array(shared["mcpServers"]!.keys), ["team-a"], "the shared file holds only every-folder servers")

        // A subfolder can choose exactly its set; nothing at all gives no config.
        try logins.chooseFolder(inner, servers: [])
        XCTAssertNil(logins.chatConfig(for: inner))
        try logins.chooseFolder(inner, servers: ["team-a", "team-b"])
        XCTAssertEqual(logins.serverNames(for: inner), ["team-a", "team-b"])
        XCTAssertEqual(logins.folderServers([inner, other]).map(\.custom), [true, false])

        // Renames and removals carry into the rules; reset follows the parents again.
        try logins.rename("team-b", to: "team-c")
        XCTAssertEqual(logins.serverNames(for: site), ["team-c"])
        try logins.setFolder(inner, on: [], off: [])
        XCTAssertEqual(logins.serverNames(for: inner), ["team-c"])
        try logins.remove("team-c")
        XCTAssertEqual(logins.serverNames(for: site), [])
        XCTAssertThrowsError(try logins.setFolder(site, on: ["missing"], off: []))

        // The launcher uses the folder's set.
        try logins.setEverywhere("team-a", false)
        XCTAssertNil(logins.chatConfig(for: other))
        guard case .exec(let plan, _) = LaunchPlanner(env: env).plan(LaunchRequest(mode: .shellShim, cwd: other, args: [], environment: env.processEnv)) else { return XCTFail() }
        XCTAssertFalse(plan.extraArgs.contains { $0.contains("/mcp/") })
    }
}
