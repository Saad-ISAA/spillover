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

    // MARK: Versions side by side

    private func object(_ file: URL) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any], file.lastPathComponent)
    }

    private func entries(_ file: URL) throws -> [String: [String: Any]] {
        try XCTUnwrap(try object(file)["mcpServers"] as? [String: [String: Any]], file.lastPathComponent)
    }

    /// Every file of the server list: servers.json, config.json and the folders' files.
    private func listFiles(_ logins: McpLogins) -> [URL] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: logins.folderConfigs, includingPropertiesForKeys: nil)) ?? []
        return ([logins.folder.appendingPathComponent("servers.json"), logins.configFile] + folders)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// A list with three servers and the given folder rules, as a file holds them.
    private func rules(_ folders: [String: Any], caseInsensitive: Bool = false) throws -> (box: Sandbox, logins: McpLogins, file: URL) {
        var (box, env, runner) = try setup()
        env.caseInsensitivePaths = caseInsensitive
        let servers = ["a", "b", "c"].map { ["name": $0, "url": "https://\($0).example/mcp", "port": 34110, "headers": ["Authorization": "t"]] as [String: Any] }
        let data = try JSONSerialization.data(withJSONObject: ["servers": servers, "folders": folders])
        let file = try box.write(".spillover/mcp/servers.json", String(decoding: data, as: UTF8.self), mode: 0o600)
        return (box, McpLogins(env: env, runner: runner), file)
    }

    private func savedRules(_ file: URL) throws -> [String: [String: Any]] {
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        return try XCTUnwrap(saved["folders"] as? [String: [String: Any]])
    }

    /// On a Mac /tmp, /var and /etc are links into /private. A link in the home stands in for them.
    func testAFolderHasOneKeyWhetherOrNotItExistsAndThroughALink() throws {
        let (box, logins, file) = try rules([:])
        let real = try box.mkdir("private/tmp").path
        let link = box.home.appendingPathComponent("tmp").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        for (n, set) in [link, real].enumerated() {
            let child = "/site\(n)"
            try logins.setFolder(set + child, on: [], off: ["a"])
            for exists in [false, true] {
                if exists { try box.mkdir("private/tmp" + child) }
                for path in [link + child, real + child, real + child + "/", link + child + "/inner/deeper"] {
                    XCTAssertEqual(logins.serverNames(for: path), ["b", "c"], "\(path), exists: \(exists)")
                }
                XCTAssertEqual(logins.folderServers([link + child, real + child]).map(\.custom), [true, true])
            }
            try logins.setFolder((n == 0 ? real : link) + child, on: [], off: [])
            XCTAssertEqual(logins.serverNames(for: set + child), ["a", "b", "c"], "taken away through the other path")
        }
        XCTAssertNil((try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["folders"])
    }

    func testAnOldRuleUnderALinkStillMatchesAndOnlyASaveRewritesIt() throws {
        let (box, _, _) = try rules([:])
        let real = try box.mkdir("real").path
        let link = box.home.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        let data = Data("""
            {"servers":[{"name":"a","url":"https://a.example/mcp","port":34110}],"folders":{"\(link)/app":{"on":[],"off":["a"],"note":"why"},"odd":{"on":["a"],"off":[]}}}
            """.utf8)
        let file = try box.write(".spillover/mcp/servers.json", String(decoding: data, as: UTF8.self), mode: 0o600)
        let logins = McpLogins(env: box.env, runner: FakeRunner())
        XCTAssertEqual(logins.serverNames(for: link + "/app"), [])
        XCTAssertEqual(logins.serverNames(for: real + "/app/inner"), [])
        XCTAssertEqual(try Data(contentsOf: file), data, "reading does not rewrite")

        try logins.setFolder(real + "/other", on: ["a"], off: [])
        let saved = try savedRules(file)
        XCTAssertEqual(saved.keys.sorted(), [real + "/app", real + "/other", "odd"].sorted())
        XCTAssertEqual(saved[real + "/app"]?["note"] as? String, "why")
    }

    /// Two old rules that turn out to be one folder become one; where they disagree, off wins.
    func testTwoRulesForOneFolderAreMergedAndOffWins() throws {
        let (box, _, _) = try rules([:])
        let real = try box.mkdir("real").path
        let link = box.home.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        let w = try rules([
            link: ["on": ["a", "b"], "off": [], "note": "link", "extra": 1], real: ["on": ["c"], "off": ["a"], "note": "real"],
        ])
        XCTAssertEqual(w.logins.serverNames(for: real), ["b", "c"])
        try w.logins.setEverywhere("b", false)
        let saved = try savedRules(w.file)
        XCTAssertEqual(saved.keys.sorted(), [real])
        XCTAssertEqual(saved[real]?["on"] as? [String], ["b", "c"])
        XCTAssertEqual(saved[real]?["off"] as? [String], ["a"])
        XCTAssertEqual(saved[real]?["note"] as? String, "real", "the rule under the folder's own path has the say")
        XCTAssertEqual(saved[real]?["extra"] as? Int, 1)
        withExtendedLifetime((box, w.box)) {}
    }

    func testCaseIsIgnoredOnlyWhereTheDiskIgnoresItAndNamesKeepTheirs() throws {
        let gone = "/nowhere/My Code"
        for insensitive in [true, false] {
            let w = try rules([gone: ["on": [], "off": ["a"]]], caseInsensitive: insensitive)
            XCTAssertEqual(w.logins.serverNames(for: "/nowhere/my code/app"), insensitive ? ["b", "c"] : ["a", "b", "c"])
            try w.logins.setFolder("/nowhere/MY CODE", on: [], off: ["b"])
            XCTAssertEqual(try savedRules(w.file).keys.sorted(), insensitive ? [gone] : ["/nowhere/MY CODE", gone])
        }
    }

    /// What 0.1.28 leaves after a sync: the list's servers, without the entries it doesn't know.
    private func writeWithoutEntries(_ names: [String], to file: URL) throws {
        let kept = try entries(file).filter { !names.contains($0.key) }
        try JSONSerialization.data(withJSONObject: ["mcpServers": kept], options: [.prettyPrinted, .sortedKeys]).write(to: file)
    }

    func testWhatANewerVersionAddedSurvivesThisVersionsSavesAndSyncs() throws {
        let (box, env, runner) = try setup()
        let site = try box.mkdir("site").path
        let later: [String: Any] = ["type": "sse", "url": "https://later.example/sse", "retries": 3, "ratio": 0.5, "eager": true, "extra": ["a": [1, NSNull(), "x"]]]
        let newer: [String: Any] = [
            "servers": [["name": "team-a", "url": "https://a.example/mcp", "port": 34110, "headers": ["Authorization": "Bearer t1"], "label": ["en": "Team"]]],
            "folders": [site: ["on": [], "off": ["team-a"], "note": "why"]],
            "entries": ["later": later],
            "future": ["deep": [1, 2]],
        ]
        try box.write(".spillover/mcp/servers.json", String(decoding: try JSONSerialization.data(withJSONObject: newer), as: UTF8.self), mode: 0o600)
        let logins = McpLogins(env: env, runner: runner)

        try logins.sync()
        XCTAssertEqual(try entries(logins.configFile).keys.sorted(), ["later", "team-a"])
        XCTAssertEqual(try entries(logins.configFile)["later"] as NSDictionary?, later as NSDictionary, "written out as it is")
        let folderFile = try XCTUnwrap(logins.chatConfig(for: site))
        XCTAssertEqual(try entries(folderFile).keys.sorted(), ["later"])

        // Every kind of save: add, rename, default, folder rule, own server, remove.
        try logins.add(name: "team-b", url: "https://b.example/mcp", token: "t2")
        try logins.rename("team-a", to: "team-c")
        try logins.setEverywhere("team-c", false)
        try logins.setFolder(site, on: ["team-c"], off: [])
        try logins.installOwnServer(command: "/opt/sp/bin/spillover")
        try logins.removeOwnServer()
        try logins.remove("team-b")
        let saved = try object(logins.folder.appendingPathComponent("servers.json"))
        XCTAssertEqual(saved["future"] as? NSDictionary, ["deep": [1, 2]] as NSDictionary)
        XCTAssertEqual(saved["entries"] as? NSDictionary, ["later": later] as NSDictionary)
        let server = try XCTUnwrap((saved["servers"] as? [[String: Any]])?.first)
        XCTAssertEqual(server["name"] as? String, "team-c")
        XCTAssertEqual(server["label"] as? NSDictionary, ["en": "Team"] as NSDictionary)
        XCTAssertEqual((saved["folders"] as? [String: [String: Any]])?[site]?["note"] as? String, "why")
        XCTAssertEqual(try entries(logins.configFile).keys.sorted(), ["later"])

        // Its name is taken, as any other server's is.
        XCTAssertThrowsError(try logins.add(name: "later", url: "https://l.example/mcp", token: "t"))
        XCTAssertThrowsError(try logins.rename("team-c", to: "later"))
    }

    func testAnEntryAnOlderVersionDroppedFromChatsComesBack() throws {
        let (box, env, runner) = try setup()
        let logins = McpLogins(env: env, runner: runner)
        try logins.add(name: "team-a", url: "https://a.example/mcp", token: "t1")
        try logins.installOwnServer(command: "/opt/sp/bin/spillover")
        let folder = try box.mkdir("p").path

        try writeWithoutEntries(["spillover"], to: logins.configFile)
        try logins.sync()
        XCTAssertEqual(try entries(logins.configFile).keys.sorted(), ["spillover", "team-a"])

        // A chat that starts before the next sync gets it too.
        try writeWithoutEntries(["spillover"], to: logins.configFile)
        XCTAssertEqual(logins.chatConfig(for: folder), logins.configFile)
        XCTAssertEqual(try entries(logins.configFile).keys.sorted(), ["spillover", "team-a"])
    }

    func testARemovedRenamedOrSwitchedOffServerStaysGoneFromEveryFile() throws {
        let (box, env, runner) = try setup()
        let logins = McpLogins(env: env, runner: runner)
        try logins.installOwnServer(command: "/opt/sp/bin/spillover")
        for (name, token) in [("gone", "gone-token"), ("old-name", "t2"), ("off-here", "t3"), ("only-there", "t4")] {
            try logins.add(name: name, url: "https://\(name).example/mcp", token: token)
        }
        let site = try box.mkdir("site").path
        try logins.chooseFolder(site, servers: ["gone", "old-name", "off-here"])
        let before = try XCTUnwrap(logins.chatConfig(for: site))
        XCTAssertNotEqual(before, logins.configFile)
        let stale = try Data(contentsOf: logins.configFile), staleFolder = try Data(contentsOf: before)

        try logins.remove("gone")
        try logins.rename("old-name", to: "new-name")
        try logins.chooseFolder(site, servers: ["new-name"])
        func check(_ when: String) throws {
            for file in listFiles(logins) {
                let text = try String(contentsOf: file, encoding: .utf8)
                XCTAssertFalse(text.contains("gone"), "\(when): \(file.lastPathComponent)")
                XCTAssertFalse(text.contains("old-name\""), "\(when): \(file.lastPathComponent)")
            }
            XCTAssertEqual(try entries(logins.configFile).keys.sorted(), ["new-name", "off-here", "only-there", "spillover"], when)
            XCTAssertEqual(try entries(try XCTUnwrap(logins.chatConfig(for: site))).keys.sorted(), ["new-name", "spillover"], when)
        }
        try check("after the change")

        // Another version puts its old files back: they still are not a source.
        try stale.write(to: logins.configFile)
        try staleFolder.write(to: before)
        try logins.sync()
        try check("after old files came back")
    }

    func testRemovingSpilloversServerLeavesNoTraceOfIt() throws {
        let (box, env, runner) = try setup()
        let logins = McpLogins(env: env, runner: runner)
        try logins.add(name: "team-a", url: "https://a.example/mcp", token: "t1")
        try logins.add(name: "team-b", url: "https://b.example/mcp", token: "t2")
        try logins.installOwnServer(command: "/opt/sp/bin/spillover")
        let none = try box.mkdir("none").path, one = try box.mkdir("one").path
        try logins.chooseFolder(none, servers: [])
        try logins.chooseFolder(one, servers: ["team-a"])
        for f in [none, one] { XCTAssertNotNil(try entries(try XCTUnwrap(logins.chatConfig(for: f)))["spillover"]) }

        XCTAssertTrue(try logins.removeOwnServer())
        XCTAssertNil(logins.ownServer())
        for file in listFiles(logins) {
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("spillover\""), file.lastPathComponent)
        }
        XCTAssertNil(logins.chatConfig(for: none))
        XCTAssertEqual(try entries(try XCTUnwrap(logins.chatConfig(for: one))).keys.sorted(), ["team-a"])
    }

    func testAnOwnServerInstalledBeforeEntriesWereKeptStaysInstalled() throws {
        let (box, env, runner) = try setup()
        try box.write(".spillover/mcp/servers.json", #"{"servers": [], "spillover": "/opt/sp/bin/spillover"}"#, mode: 0o600)
        let logins = McpLogins(env: env, runner: runner)
        XCTAssertEqual(logins.ownServer(), "/opt/sp/bin/spillover")
        try logins.add(name: "team-a", url: "https://a.example/mcp", token: "t1")
        XCTAssertEqual(try entries(logins.configFile)["spillover"]?["args"] as? [String], ["mcp-server"])
        XCTAssertTrue(try logins.removeOwnServer())
        XCTAssertNil(logins.ownServer())
        XCTAssertNil(try entries(logins.configFile)["spillover"])
    }

    func testASecondSyncChangesNothingAndFilesStayPrivate() throws {
        let (box, env, runner) = try setup()
        let logins = McpLogins(env: env, runner: runner)
        try logins.add(name: "team-a", url: "https://a.example/mcp", token: "t1")
        try logins.add(name: "team-b", url: "https://b.example/mcp", token: "t2")
        try logins.installOwnServer(command: "/opt/sp/bin/spillover")
        let site = try box.mkdir("site").path
        try logins.chooseFolder(site, servers: ["team-a"])
        _ = logins.chatConfig(for: site)
        try logins.remove("team-b")
        try logins.sync()
        func state() throws -> [String: String] {
            var out: [String: String] = [:]
            for file in listFiles(logins) {
                let a = try FileManager.default.attributesOfItem(atPath: file.path)
                XCTAssertEqual((a[.posixPermissions] as? NSNumber)?.intValue, 0o600, file.lastPathComponent)
                // Every write makes a new file, so the same inode means nothing was written.
                out[file.lastPathComponent] = "\(a[.systemFileNumber] ?? "") \(try String(contentsOf: file, encoding: .utf8))"
            }
            return out
        }
        let first = try state()
        XCTAssertEqual(first.count, 3)
        try logins.sync()
        _ = logins.chatConfig(for: site)
        XCTAssertEqual(try state(), first)
    }

    /// A sync that read the list before a removal must not write it out after.
    func testASyncWaitsForAChangeInProgress() throws {
        let (box, env, runner) = try setup()
        defer { withExtendedLifetime(box) {} }
        let logins = McpLogins(env: env, runner: runner)
        try logins.add(name: "team-a", url: "https://a.example/mcp", token: "t1")
        try FileManager.default.removeItem(at: logins.configFile)
        let done = expectation(description: "synced")
        try SafeFS.withLock(root: env.paths.root) {
            DispatchQueue.global().async {
                try? logins.sync()
                done.fulfill()
            }
            Thread.sleep(forTimeInterval: 0.3)
            try SafeFS.writeAtomic(Data(#"{"servers": []}"#.utf8), to: logins.folder.appendingPathComponent("servers.json"))
        }
        wait(for: [done], timeout: 10)
        let text = (try? String(contentsOf: logins.configFile, encoding: .utf8)) ?? ""
        XCTAssertFalse(text.contains("team-a"), "the removed server was written out again")
    }
}
