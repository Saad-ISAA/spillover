import Foundation
import XCTest

@testable import SpilloverCore

/// Folder-only (local-scope) MCP servers in the normal setup. Everything here is made up: a
/// temporary home, a fake `.claude.json` and a fake `claude`.
final class McpScopesTests: XCTestCase {
    /// Values that must never show up in what Spillover lists or prints.
    static let secretCommand = "/opt/fake-tools/bin/notes-server-zq7"
    static let secretArg = "--api-key=fake-key-zq7"
    static let secretEnv = "FAKE_TOKEN_VALUE_ZQ7"
    static let secretURL = "https://wiki.example.test/mcp?key=fake-zq7"

    private struct World {
        let box: Sandbox
        let env: SBEnvironment
        let runner: FakeRunner
        let site: String
        let other: String
    }

    private func setup(user: [String: Any] = [:], local extra: [String: [String: Any]] = [:]) throws -> World {
        let box = try Sandbox()
        let node = try box.fakeExecutable("tools/node")
        _ = try box.fakeExecutable("tools/npm")
        let claude = try box.fakeExecutable("tools/claude")
        try box.mkdir(".spillover")
        var env = box.env
        env.processEnv = ["PATH": node.deletingLastPathComponent().path, "SPILLOVER_REAL_CLAUDE": claude.path]
        let site = try box.mkdir("code/site").path
        let other = try box.mkdir("code/other").path
        var projects: [String: Any] = [
            site: ["mcpServers": [
                "notes": ["type": "stdio", "command": Self.secretCommand, "args": [Self.secretArg], "env": ["TOKEN": Self.secretEnv]],
                "wiki": ["type": "http", "url": "https://wiki.example.test/mcp"],
            ]],
            other: ["mcpServers": ["notes": ["command": Self.secretCommand], "feed": ["type": "sse", "url": Self.secretURL, "headers": ["X-Key": Self.secretEnv]]]],
            box.home.appendingPathComponent("code/empty").path: ["allowedTools": []],
        ]
        for (folder, servers) in extra { projects[folder] = ["mcpServers": servers] }
        let state = try JSONSerialization.data(withJSONObject: ["mcpServers": user, "projects": projects])
        try box.write(".claude.json", String(data: state, encoding: .utf8)!)
        let runner = FakeRunner()
        let bridge = McpLogins(env: env).bridgeFolder.appendingPathComponent("node_modules/mcp-remote/dist")
        runner.handler = { exe, _ in
            if exe.hasSuffix("/npm") {
                try? FileManager.default.createDirectory(at: bridge, withIntermediateDirectories: true)
                for f in ["proxy.js", "client.js"] { FileManager.default.createFile(atPath: bridge.appendingPathComponent(f).path, contents: Data()) }
            }
            return CommandResult(status: 0)
        }
        return World(box: box, env: env, runner: runner, site: site, other: other)
    }

    private func assertNoValues(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        for secret in [Self.secretCommand, Self.secretArg, Self.secretEnv, "fake-zq7", "zq7"] {
            XCTAssertFalse(text.contains(secret), "leaked \(secret)", file: file, line: line)
        }
    }

    func testListsNamesFoldersAndKindsOnly() throws {
        let w = try setup()
        defer { withExtendedLifetime(w.box) {} }
        let local = McpScopes(env: w.env).local()
        XCTAssertEqual(local.map(\.name), ["feed", "notes", "notes", "wiki"])
        XCTAssertEqual(local.map(\.folder), [w.other, w.other, w.site, w.site])
        XCTAssertEqual(local.map(\.kind), ["sse", "stdio", "stdio", "http"])
        XCTAssertEqual(local.map(\.signsInOnce), [true, false, false, true], "http and sse with an https address move into the MCP logins")
        XCTAssertEqual(local.last?.hint, "wiki is set only for ~/code/site in your normal setup and won't reach other accounts")

        let encoder = JSONEncoder()
        let json = String(decoding: try encoder.encode(local), as: UTF8.self)
        assertNoValues(json)
        let report = String(decoding: try encoder.encode(StateReport.build(env: w.env, sessions: [])), as: UTF8.self)
        assertNoValues(report)
        XCTAssertEqual(StateReport.build(env: w.env, sessions: []).mcpLogins.local.map(\.hint), local.map(\.hint))
        XCTAssertTrue(report.contains("won't reach other accounts"))
    }

    func testFindNeedsAFolderWhenSeveralSetTheName() throws {
        let w = try setup()
        defer { withExtendedLifetime(w.box) {} }
        let scopes = McpScopes(env: w.env)
        XCTAssertThrowsError(try scopes.find("notes")) { XCTAssertEqual($0 as? McpScopes.ScopeError, .severalFolders("notes", ["~/code/other", "~/code/site"])) }
        XCTAssertEqual(try scopes.find("notes", folder: w.site + "/").folder, w.site)
        XCTAssertThrowsError(try scopes.find("wiki", folder: w.other))
        XCTAssertThrowsError(try scopes.find("missing")) { XCTAssertEqual($0 as? McpScopes.ScopeError, .unknown("missing")) }
    }

    func testAStdioServerMovesToTheUserScopeInItsFolder() throws {
        let w = try setup()
        defer { withExtendedLifetime(w.box) {} }
        let scopes = McpScopes(env: w.env, runner: w.runner)
        XCTAssertTrue(try scopes.find("notes", folder: w.site).confirm.contains("every folder"))
        XCTAssertEqual(try scopes.share("notes", folder: w.site), .everywhere("notes"))

        let calls = w.runner.calls.filter { $0.args.first == "mcp" }
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0].args, ["mcp", "add-json", "-s", "user", "--", "notes", "-"], "no value of the entry in the arguments; -- before the name")
        let entry = try JSONSerialization.jsonObject(with: XCTUnwrap(calls[0].stdin)) as? [String: Any]
        XCTAssertEqual(entry?["command"] as? String, Self.secretCommand, "the entry goes to Claude whole, on standard input")
        XCTAssertEqual((entry?["env"] as? [String: String])?["TOKEN"], Self.secretEnv)
        XCTAssertEqual(calls[1].args, ["mcp", "remove", "-s", "local", "--", "notes"])
        for call in calls {
            XCTAssertEqual(call.directory?.path, w.site, "run in the server's folder")
            XCTAssertEqual(call.env?["PWD"], w.site, "PWD names the folder too, so Claude keys the local scope by it")
            XCTAssertNil(call.env?["CLAUDE_CONFIG_DIR"], "run as the normal setup")
            assertNoValues(call.args.joined(separator: " "))
        }
        XCTAssertNil(calls[1].stdin)
    }

    func testInsideAClaudeChatNothingRuns() throws {
        var w = try setup()
        defer { withExtendedLifetime(w.box) {} }
        var env = w.env
        env.processEnv["CLAUDECODE"] = "1"
        w = World(box: w.box, env: env, runner: w.runner, site: w.site, other: w.other)
        XCTAssertThrowsError(try McpScopes(env: w.env, runner: w.runner).share("notes", folder: w.site)) {
            XCTAssertEqual($0 as? McpScopes.ScopeError, .insideClaude)
        }
        XCTAssertTrue(w.runner.calls.filter { $0.args.first == "mcp" }.isEmpty)
    }

    func testANameAlreadyInTheUserScopeIsRefused() throws {
        let w = try setup(user: ["notes": ["type": "stdio", "command": "x"]])
        defer { withExtendedLifetime(w.box) {} }
        let scopes = McpScopes(env: w.env, runner: w.runner)
        XCTAssertThrowsError(try scopes.share("notes", folder: w.site)) { XCTAssertEqual($0 as? McpScopes.ScopeError, .userClash("notes")) }
        XCTAssertTrue(w.runner.calls.filter { $0.args.first == "mcp" }.isEmpty, "nothing was run")
    }

    func testAFailedAddChangesNothingAndHidesTheEntry() throws {
        let w = try setup()
        defer { withExtendedLifetime(w.box) {} }
        w.runner.handler = { _, args in
            args.contains("add-json")
                ? CommandResult(status: 1, stderr: "Invalid config: \(Self.secretCommand) \(Self.secretArg)\nPermission denied")
                : CommandResult(status: 0)
        }
        let scopes = McpScopes(env: w.env, runner: w.runner)
        XCTAssertThrowsError(try scopes.share("notes", folder: w.site)) { error in
            guard case .addFailed(_, let why) = error as? McpScopes.ScopeError else { return XCTFail("\(error)") }
            XCTAssertEqual(why, "Permission denied")
            self.assertNoValues(error.localizedDescription)
        }
        XCTAssertFalse(w.runner.calls.contains { $0.args.contains("remove") }, "no remove after a failed add")
    }

    func testAFailedRemoveSaysTheServerIsInBothPlaces() throws {
        let w = try setup()
        defer { withExtendedLifetime(w.box) {} }
        w.runner.handler = { _, args in
            args.contains("remove") ? CommandResult(status: 1, stderr: "No local server found") : CommandResult(status: 0)
        }
        let scopes = McpScopes(env: w.env, runner: w.runner)
        XCTAssertThrowsError(try scopes.share("notes", folder: w.site)) { error in
            XCTAssertEqual(error as? McpScopes.ScopeError, .removeFailed(name: "notes", folder: "~/code/site", why: "No local server found"))
            XCTAssertTrue(error.localizedDescription.contains("set in both places"))
            XCTAssertTrue(error.localizedDescription.contains("claude mcp remove -s local -- notes"))
        }
    }

    /// Claude can write the user-scope entry and then fail, or be stopped at the timeout.
    func testAnAddThatFailsAfterWritingSaysTheServerIsInBothPlaces() throws {
        for timedOut in [true, false] {
            let w = try setup()
            defer { withExtendedLifetime(w.box) {} }
            let state = w.box.home.appendingPathComponent(".claude.json")
            w.runner.handler = { _, args in
                guard args.contains("add-json") else { return CommandResult(status: 0) }
                var obj = (try? JSONSerialization.jsonObject(with: Data(contentsOf: state))) as? [String: Any] ?? [:]
                obj["mcpServers"] = ["notes": ["type": "stdio", "command": "x"]]
                try? JSONSerialization.data(withJSONObject: obj).write(to: state)
                return CommandResult(status: timedOut ? -1 : 1, stderr: timedOut ? "" : "Lock lost", timedOut: timedOut)
            }
            XCTAssertThrowsError(try McpScopes(env: w.env, runner: w.runner).share("notes", folder: w.site)) { error in
                guard case .removeFailed(let n, let f, let why) = error as? McpScopes.ScopeError else { return XCTFail("\(error)") }
                XCTAssertEqual([n, f], ["notes", "~/code/site"])
                XCTAssertTrue(why.contains(timedOut ? "timed out" : "Lock lost"), why)
                XCTAssertTrue(error.localizedDescription.contains("set in both places"))
                XCTAssertFalse(error.localizedDescription.contains("nothing was changed"))
            }
            XCTAssertFalse(w.runner.calls.contains { $0.args.contains("remove") })
        }
    }

    func testAGoneFolderIsLeftAlone() throws {
        let w = try setup(local: ["/nowhere/fake-folder-gone": ["solo": ["command": "x"]]])
        defer { withExtendedLifetime(w.box) {} }
        XCTAssertThrowsError(try McpScopes(env: w.env, runner: w.runner).share("solo")) {
            XCTAssertEqual($0 as? McpScopes.ScopeError, .folderGone("/nowhere/fake-folder-gone"))
        }
    }

    func testAnHttpServerMovesIntoSpilloverForItsFolderAndReachesARoutedAccount() throws {
        let w = try setup()
        defer { withExtendedLifetime(w.box) {} }
        let scopes = McpScopes(env: w.env, runner: w.runner)
        XCTAssertTrue(try scopes.find("wiki").confirm.contains("signs in once"))
        guard case .login(let server) = try scopes.share("wiki") else { return XCTFail("should move into the MCP logins") }
        XCTAssertEqual(server.name, "wiki")
        XCTAssertTrue(w.runner.calls.contains { $0.args == ["mcp", "remove", "-s", "local", "--", "wiki"] && $0.directory?.path == w.site })
        XCTAssertFalse(w.runner.calls.contains { $0.args.contains("add-json") })

        let logins = McpLogins(env: w.env, runner: w.runner)
        XCTAssertEqual(logins.status().map(\.everywhere), [false], "it keeps to its folder")
        XCTAssertEqual(logins.serverNames(for: w.site), ["wiki"])
        XCTAssertEqual(logins.serverNames(for: w.site + "/inner"), ["wiki"])
        XCTAssertEqual(logins.serverNames(for: w.other), [])

        // Once signed in, a chat in that folder on a routed account gets it; another folder does not.
        let dir = logins.signInFolder("wiki").appendingPathComponent("mcp-remote-v1")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dir.appendingPathComponent("\(McpLogins.hash("https://wiki.example.test/mcp"))_tokens.json").path, contents: Data("{}".utf8))
        try logins.sync()
        let service = AppService(env: w.env)
        let work = try service.profiles.create(displayName: "work")
        try service.assign(folder: w.site, to: work.id)
        try service.assign(folder: w.other, to: work.id)
        guard case .exec(let plan, _) = LaunchPlanner(env: w.env).plan(LaunchRequest(mode: .shellShim, cwd: w.site, args: [], environment: w.env.processEnv))
        else { return XCTFail() }
        XCTAssertEqual(plan.environment["CLAUDE_CONFIG_DIR"], work.configDir, "the chat runs on the routed account")
        let config = try XCTUnwrap(plan.extraArgs.first { $0.hasPrefix("--mcp-config=") && $0.contains("/mcp/") }?.dropFirst("--mcp-config=".count))
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: String(config)))) as! [String: [String: Any]]
        XCTAssertEqual(Array(obj["mcpServers"]!.keys), ["wiki"])
        guard case .exec(let otherPlan, _) = LaunchPlanner(env: w.env).plan(LaunchRequest(mode: .shellShim, cwd: w.other, args: [], environment: w.env.processEnv))
        else { return XCTFail() }
        XCTAssertFalse(otherPlan.extraArgs.contains { $0.contains("/mcp/") })
    }

    func testAFailedRemoveStillLeavesAMovedInServerInItsFolderOnly() throws {
        let w = try setup()
        defer { withExtendedLifetime(w.box) {} }
        let installs = w.runner.handler
        w.runner.handler = { exe, args in args.contains("remove") ? CommandResult(status: 1, stderr: "busy") : installs(exe, args) }
        XCTAssertThrowsError(try McpScopes(env: w.env, runner: w.runner).share("wiki")) {
            guard case .removeFailed = $0 as? McpLogins.McpError else { return XCTFail("\($0)") }
        }
        let logins = McpLogins(env: w.env, runner: w.runner)
        XCTAssertEqual(logins.status().map(\.name), ["wiki"])
        XCTAssertEqual(logins.status().map(\.everywhere), [false], "never every folder, even though the remove failed")
        XCTAssertEqual(logins.serverNames(for: w.site), ["wiki"])
        XCTAssertEqual(logins.serverNames(for: w.other), [])
        XCTAssertEqual(logins.serverNames(for: w.box.home.path), [])
    }

    func testEveryGroupedPlaceIsListedAndTheServerStaysInTheFolders() throws {
        let w = try setup()
        defer { withExtendedLifetime(w.box) {} }
        // Another account has the same address user-wide, under another name, and in a folder.
        let work = try AppService(env: w.env).profiles.create(displayName: "work")
        let dir = try XCTUnwrap(work.configDir)
        let third = try w.box.mkdir("code/third").path
        let state: [String: Any] = [
            "mcpServers": ["team-wiki": ["type": "http", "url": "https://wiki.example.test/mcp"]],
            "projects": [third: ["mcpServers": ["wiki-here": ["type": "http", "url": "https://wiki.example.test/mcp"]]]],
        ]
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: state).write(to: URL(fileURLWithPath: dir).appendingPathComponent(".claude.json"))

        let scopes = McpScopes(env: w.env, runner: w.runner)
        let confirm = try scopes.find("wiki").confirm
        for place in ["every folder (as team-wiki)", "~/code/third (as wiki-here)", "~/code/site (as wiki)"] {
            XCTAssertTrue(confirm.contains(place), "\(place) missing from: \(confirm)")
        }
        XCTAssertTrue(confirm.contains("go only to ~/code/site, ~/code/third") || confirm.contains("go only to ~/code/third, ~/code/site"), confirm)
        try scopes.share("wiki")
        let removes = w.runner.calls.filter { $0.args.prefix(2) == ["mcp", "remove"] }.map(\.args)
        XCTAssertEqual(Set(removes), [["mcp", "remove", "-s", "user", "--", "team-wiki"], ["mcp", "remove", "-s", "local", "--", "wiki-here"], ["mcp", "remove", "-s", "local", "--", "wiki"]])
        let logins = McpLogins(env: w.env, runner: w.runner)
        XCTAssertEqual(logins.status().map(\.everywhere), [false], "a user-wide place elsewhere does not widen it")
        XCTAssertEqual(logins.serverNames(for: w.site), ["wiki"])
        XCTAssertEqual(logins.serverNames(for: third), ["wiki"])
        XCTAssertEqual(logins.serverNames(for: w.other), [])
    }

    func testConfirmAsksToCloseOpenChatsInTheFolder() throws {
        let w = try setup()
        defer { withExtendedLifetime(w.box) {} }
        for server in McpScopes(env: w.env).local() {
            XCTAssertTrue(server.confirm.contains("Close open chats in \(server.folder.replacingOccurrences(of: w.box.home.path, with: "~")) first"), server.confirm)
        }
    }

    func testANameInSpilloversLoginsIsRefused() throws {
        let w = try setup()
        defer { withExtendedLifetime(w.box) {} }
        try McpLogins(env: w.env, runner: w.runner).add(name: "notes", url: "https://n.example.test/mcp", token: "fake")
        XCTAssertThrowsError(try McpScopes(env: w.env, runner: w.runner).share("notes", folder: w.site)) {
            XCTAssertEqual($0 as? McpScopes.ScopeError, .loginClash("notes"))
        }
    }

    func testFailureTextDropsLinesWithValues() {
        XCTAssertEqual(McpScopes.safe("bad: secret-value\nother problem", hiding: ["secret-value"], status: 2), "other problem")
        XCTAssertEqual(McpScopes.safe("secret-value", hiding: ["secret-value"], status: 2), "claude exited with status 2")
        XCTAssertEqual(Set(McpScopes.values(["a": "x1", "b": ["y1", ["c": "z1"]], "n": 3])), ["x1", "y1", "z1"])
    }
}
