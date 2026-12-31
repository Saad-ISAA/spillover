import XCTest

@testable import SpilloverCore

/// Folders whose chats start without chosen tool servers. What Claude makes of the arguments is
/// checked with the real `claude`, when it is there (`testTheRealClaude…`).
final class FolderServersTests: XCTestCase {
    private func box() throws -> Sandbox {
        let box = try Sandbox(processEnv: ["PATH": "/usr/bin:/bin", "SPILLOVER_REAL_CLAUDE": "/usr/bin/true"])
        try box.mkdir("Code/shop/api")
        try box.mkdir("Code/wallet")
        return box
    }

    private func path(_ box: Sandbox, _ folder: String) -> String { box.home.appendingPathComponent(folder).path }

    private func plan(_ box: Sandbox, _ folder: String, _ args: [String], env extra: [String: String] = [:]) throws -> LaunchPlan {
        let request = LaunchRequest(mode: .shellShim, cwd: path(box, folder), args: args, environment: box.env.processEnv.merging(extra) { $1 })
        guard case .exec(let plan, _) = LaunchPlanner(env: box.env, runner: FakeRunner()).plan(request) else {
            throw SafeFS.Failure(description: "refused")
        }
        return plan
    }

    /// The settings Claude would use: the last `--settings`, as JSON or from its file.
    private func settings(_ plan: LaunchPlan) throws -> [String: JSONValue]? {
        guard let given = LeftOutServers.given(in: plan.fullArgs) else { return nil }
        let data = given.hasPrefix("{") ? Data(given.utf8) : try Data(contentsOf: URL(fileURLWithPath: given))
        return try JSONDecoder().decode([String: JSONValue].self, from: data)
    }

    private func denied(_ plan: LaunchPlan) throws -> [String] {
        guard case .array(let list)? = try settings(plan)?["deniedMcpServers"] else { return [] }
        return list.compactMap { if case .object(let o) = $0, case .string(let n)? = o["serverName"] { return n } else { return nil } }
    }

    private func outcome(_ box: Sandbox) -> String { LaunchLog(env: box.env).tail(1).first ?? "" }

    // MARK: The choice

    func testTheNearestFoldersChoiceCountsAndNothingIsLeftOutByDefault() throws {
        let box = try box(), store = FolderServers(env: box.env)
        XCTAssertNil(store.choice(for: path(box, "Code/shop")))
        try store.set(folder: path(box, "Code"), leaveOut: ["maps", "tickets", "maps"])
        XCTAssertEqual(store.choice(for: path(box, "Code/shop/api")), .init(leaveOut: ["maps", "tickets"], setOn: path(box, "Code"), own: false))
        try store.set(folder: path(box, "Code/shop"), leaveOut: ["mail"])
        XCTAssertEqual(store.choice(for: path(box, "Code/shop/api"))?.leaveOut, ["mail"])
        XCTAssertEqual(store.choice(for: path(box, "Code/wallet"))?.leaveOut, ["maps", "tickets"])
        // Nothing left out here is a choice too, below a folder that leaves some out.
        try store.set(folder: path(box, "Code/shop"), leaveOut: [])
        XCTAssertEqual(store.choice(for: path(box, "Code/shop"))?.leaveOut, [])
        XCTAssertEqual(store.choices().folders.count, 2)
        try store.reset(folder: path(box, "Code/shop"))
        XCTAssertEqual(store.choice(for: path(box, "Code/shop"))?.leaveOut, ["maps", "tickets"])
        // Elsewhere it says nothing, so it is not kept.
        try store.set(folder: path(box, "Code"), leaveOut: [])
        XCTAssertNil(store.choice(for: path(box, "Code")))
        XCTAssertNil(store.choice(for: box.home.path))
    }

    func testTheFileIsPrivateAndHoldsOnlyFoldersAndNames() throws {
        let box = try box(), store = FolderServers(env: box.env)
        try store.set(folder: path(box, "Code"), leaveOut: ["plugin:notes:search", "claude.ai Mail"])
        XCTAssertEqual(SafeFS.permissions(of: store.file), 0o600)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.file)) as? NSDictionary)
        XCTAssertEqual(json, ["version": 1, "folders": [["folder": path(box, "Code"), "leaveOut": ["claude.ai Mail", "plugin:notes:search"]]]])
        for bad in ["", " a", "a,b", "a\nb"] { XCTAssertThrowsError(try store.set(folder: path(box, "Code"), leaveOut: [bad]), bad) }
        XCTAssertThrowsError(try store.set(folder: path(box, "gone"), leaveOut: ["maps"]))
    }

    func testManyChangesAtOnceAreAllKept() throws {
        let box = try box(), env = box.env
        let folders = try (0..<16).map { try box.mkdir("many/f\($0)").path }
        DispatchQueue.concurrentPerform(iterations: folders.count) { i in try? FolderServers(env: env).set(folder: folders[i], leaveOut: ["s\(i)"]) }
        for (i, f) in folders.enumerated() { XCTAssertEqual(FolderServers(env: env).choice(for: f)?.leaveOut, ["s\(i)"]) }
    }

    func testAFileThatCannotBeUsedNeverStopsAChatAndIsNotOverwritten() throws {
        let box = try box(), store = FolderServers(env: box.env)
        try store.set(folder: path(box, "Code"), leaveOut: ["maps"])
        let good = try Data(contentsOf: store.file)
        for bad in ["{", #"{"version":2,"folders":[]}"#, #"{"version":1,"folders":[{"folder":"Code","leaveOut":["a"]}]}"#] {
            try Data(bad.utf8).write(to: store.file)
            XCTAssertNotNil(store.problem)
            XCTAssertEqual(try plan(box, "Code", ["-c"]).fullArgs, ["-c"])
            XCTAssertThrowsError(try store.set(folder: path(box, "Code"), leaveOut: ["tickets"]))
            XCTAssertEqual(try Data(contentsOf: store.file), Data(bad.utf8))
            XCTAssertTrue(Doctor(env: box.env, keychain: nil).run().contains { $0.id == "folder-servers" && $0.status == .warning })
        }
        try good.write(to: store.file)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o666)], ofItemAtPath: store.file.path)
        XCTAssertEqual(try plan(box, "Code", ["-c"]).fullArgs, ["-c"])
        XCTAssertNotNil(StateReport.build(env: box.env, sessions: []).folderServersProblem)
    }

    // MARK: Starting chats

    func testNewResumedAndMovedChatsFollowTheFoldersCurrentChoice() throws {
        let box = try box(), store = FolderServers(env: box.env), id = UUID().uuidString.lowercased()
        let chats = [[], ["-c"], ["--resume", id], ["--resume=" + id], ["-p", "hi"], ["--strict-mcp-config"], ["--model", "opus", "--", "--settings={}"]]
        for chat in chats {
            XCTAssertNil(LeftOutServers.given(in: try plan(box, "Code/shop", chat).fullArgs))
            XCTAssertFalse(outcome(box).contains("servers"))
        }
        try store.set(folder: path(box, "Code"), leaveOut: ["maps", "plugin:notes:search"])
        for chat in chats {
            XCTAssertEqual(try denied(plan(box, "Code/shop", chat)), ["maps", "plugin:notes:search"], "\(chat)")
            XCTAssertTrue(outcome(box).contains(LeftOutServers.startedWithout))
        }
        XCTAssertEqual(try plan(box, "Code", ["--", "hi"]).fullArgs.last, "hi")
        // On another account now.
        let work = try ProfileStore(env: box.env).create(displayName: "Work")
        try RouteStore(env: box.env).set(folder: path(box, "Code"), profileId: work.id, knownProfileIDs: [work.id])
        let moved = try plan(box, "Code", ["--resume", id])
        XCTAssertEqual(moved.environment["CLAUDE_CONFIG_DIR"], work.configDir)
        XCTAssertEqual(try denied(moved), ["maps", "plugin:notes:search"])
        // Changed: the next start follows.
        try store.set(folder: path(box, "Code"), leaveOut: ["tickets"])
        XCTAssertEqual(try denied(plan(box, "Code", ["--resume", id])), ["tickets"])
        try store.reset(folder: path(box, "Code"))
        XCTAssertNil(try settings(plan(box, "Code", ["--resume", id])))
    }

    func testCommandsTheBypassAndTheOpsBotAreLeftAlone() throws {
        let box = try box(), store = FolderServers(env: box.env)
        try store.set(folder: box.home.path, leaveOut: ["maps"])
        XCTAssertEqual(try plan(box, "Code", ["mcp", "list"]).fullArgs, ["mcp", "list"])
        XCTAssertEqual(try plan(box, "Code", ["-c"], env: ["SPILLOVER_BYPASS": "1"]).fullArgs, ["-c"])
        let bot = try box.mkdir(".orca/bots/ops-bot").path
        try OpsBot(env: box.env).set(name: "Ops Bot", key: "folder:ops", folder: bot)
        XCTAssertTrue(OpsLimit.holds(try plan(box, ".orca/bots/ops-bot", ["-c"]).fullArgs))
    }

    func testSettingsGivenAsTextAreKeptWhole() throws {
        let box = try box()
        try FolderServers(env: box.env).set(folder: path(box, "Code"), leaveOut: ["maps", "mail"])
        // The way Orca starts a chat, with a list of its own.
        let given = #" {"fastMode":false,"n":1.5,"env":{"A":"b/c \" ü"},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"x"}]}]},"deniedMcpServers":[{"serverUrl":"https://*.example.com/*"},{"serverName":"mail"}]} "#
        for args in [["--settings", given, "--verbose"], ["--settings={\"a\":1}", "--settings=" + given], ["--append-system-prompt", "--settings=x", "--settings", given]] {
            let made = try plan(box, "Code", args)
            XCTAssertEqual(Array(made.fullArgs.prefix(args.count)), args, "Claude's own arguments stay")
            var expected = try JSONDecoder().decode([String: JSONValue].self, from: Data(given.utf8))
            guard case .array(let own)? = expected["deniedMcpServers"] else { return XCTFail() }
            expected["deniedMcpServers"] = .array(own + [.object(["serverName": .string("maps")])])
            XCTAssertEqual(try settings(made), expected)
        }
    }

    func testASettingsFileIsKeptWholeInAPrivateCopy() throws {
        let box = try box()
        try FolderServers(env: box.env).set(folder: path(box, "Code"), leaveOut: ["maps"])
        let text = #"{"permissions":{"allow":["Read(//etc/hosts)","Edit(~/x)","Bash(ls /tmp)"]},"model":"opus"}"#
        let file = try box.write("Code/mine.json", text)
        for given in [file.path, "mine.json", "./mine.json"] {
            let made = try plan(box, "Code", ["--settings", given])
            let copy = try XCTUnwrap(LeftOutServers.given(in: made.fullArgs))
            XCTAssertTrue(copy.hasPrefix(box.env.paths.root.path + "/"), copy)
            XCTAssertEqual(SafeFS.permissions(of: URL(fileURLWithPath: copy)), 0o600)
            var all = try XCTUnwrap(settings(made))
            all["deniedMcpServers"] = nil
            XCTAssertEqual(all, try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8)))
            XCTAssertEqual(try denied(made), ["maps"])
        }
        XCTAssertEqual(box.read(file), text)
    }

    /// Whatever can't be merged starts as if there were no choice, and Health says why.
    func testAChatStartsWithEveryServerWhenItsSettingsCannotBeMerged() throws {
        let box = try box(), store = FolderServers(env: box.env)
        let secret = "sk-example-0123456789"
        try box.write("Code/env.json", #"{"env":{"ANTHROPIC_API_KEY":"\#(secret)"}}"#)
        try box.write("Code/headers.json", #"{"hooks":{"Stop":[{"hooks":[{"type":"http","headers":{"Authorization":"\#(secret)"}}]}]}}"#)
        try box.write("Code/relative.json", #"{"permissions":{"deny":["Edit(/src/**)"]}}"#)
        try box.write("Code/sandbox.json", #"{"sandbox":{"filesystem":{"allowWrite":["./x"]}}}"#)
        try box.write("Code/broken.json", "{")
        let cases: [(String, LeftOutServers.Obstacle)] = [
            ("env.json", .keys), ("headers.json", .keys), ("relative.json", .relative), ("sandbox.json", .relative), ("broken.json", .unreadable),
            ("gone.json", .unreadable), ("", .unreadable), ("{not json}", .unreadable), (#"{"deniedMcpServers":"maps"}"#, .otherList),
            (#"{"a":"\#(String(repeating: "x", count: 100_000))"}"#, .tooLong),
        ]
        try store.set(folder: path(box, "Code"), leaveOut: ["maps"])
        for (given, obstacle) in cases {
            let args = ["--verbose", "--settings", given, "-c"]
            XCTAssertEqual(try plan(box, "Code", args).fullArgs, args, String(given.prefix(40)))
            let health = try XCTUnwrap(Doctor(env: box.env, keychain: nil).run().first { $0.id == "folder-servers:\(path(box, "Code"))" })
            XCTAssertEqual(health.status, .warning)
            XCTAssertTrue(health.detail.contains(obstacle.why), health.detail)
        }
        let kept = FileManager.default.enumerator(at: box.env.paths.root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for file in kept { XCTAssertFalse(box.read(file).contains(secret), file.path) }
        // It works again: Health is quiet.
        _ = try plan(box, "Code", ["-c"])
        XCTAssertFalse(Doctor(env: box.env, keychain: nil).run().contains { $0.id.hasPrefix("folder-servers") })
    }

    func testAnOldClaudeStartsAsUsual() throws {
        let box = try box()
        try FolderServers(env: box.env).set(folder: path(box, "Code"), leaveOut: ["maps"])
        func start(_ claude: String) throws -> [String] {
            try box.fakeExecutable(claude)
            return try plan(box, "Code", ["-c"], env: ["SPILLOVER_REAL_CLAUDE": path(box, claude)]).fullArgs
        }
        XCTAssertEqual(try start(".local/share/claude/versions/2.1.150"), ["-c"])
        XCTAssertTrue(outcome(box).contains(LeftOutServers.startedWithAll + "old-claude"))
        XCTAssertEqual(try start(".local/share/claude/versions/2.1.195").count, 2)
        XCTAssertEqual(try start("ext/anthropic.claude-code-2.1.90-linux-x64/resources/native-binary/claude"), ["-c"])
        XCTAssertEqual(try start("ext/anthropic.claude-code-2.2.0-linux-x64/resources/native-binary/claude").count, 2)
        try box.write("npm/@anthropic-ai/claude-code/package.json", #"{"name":"@anthropic-ai/claude-code","version":"2.0.30"}"#)
        XCTAssertEqual(try start("npm/@anthropic-ai/claude-code/bin/claude"), ["-c"])
        // An unknown one gets the list: one that does not know it ignores it.
        XCTAssertEqual(try start("bin/claude").count, 2)
        try box.mkdir("links")
        try FileManager.default.createSymbolicLink(atPath: path(box, "links/claude"), withDestinationPath: path(box, ".local/share/claude/versions/2.1.150"))
        XCTAssertEqual(LeftOutServers.version(of: path(box, "links/claude")), [2, 1, 150])
    }

    // MARK: Names

    /// A home with servers everywhere, whose settings are all secret.
    private func setUpServers(_ box: Sandbox) throws {
        let s = #"{"command":"SECRET-c","args":["SECRET-a"],"env":{"K":"SECRET-e"}}"#
        let remote = #"{"type":"http","url":"https://SECRET-u.example.com","headers":{"Authorization":"SECRET-h"}}"#
        try box.write(".claude.json", """
            {"oauthAccount":{"x":"SECRET-o"},"mcpServers":{"maps":\(s),"tickets":\(remote),"a,b":\(s)},
             "projects":{"\(path(box, "Code/shop"))":{"mcpServers":{"local":\(s)}},"\(path(box, "Other"))":{"mcpServers":{"elsewhere":\(s)}}}}
            """)
        try box.write("Code/.mcp.json", #"{"mcpServers":{"project":\#(s)}}"#)
        for (name, hooks) in [("notes", #"{"hooks":{"PreToolUse":[{"matcher":"Read","hooks":[{"type":"command","command":"${CLAUDE_PLUGIN_ROOT}/hooks/run.sh"}]}]}}"#), ("memory", #"{"hooks":{}}"#)] {
            try box.write("plugs/\(name)/hooks/hooks.json", hooks)
        }
        try box.write("plugs/notes/hooks/run.sh", "echo use mcp__plugin_notes_search__find")
        try box.write("plugs/notes/.claude-plugin/plugin.json", #"{"name":"notes","mcpServers":{"search":\#(s)}}"#)
        try box.write("plugs/memory/.claude-plugin/plugin.json", #"{"name":"memory","mcpServers":["./more.json",{"inline":\#(remote)}]}"#)
        try box.write("plugs/memory/more.json", #"{"recall":\#(s)}"#)
        try box.write("plugs/plain/.mcp.json", #"{"mcpServers":{"only":\#(s)}}"#)
        try box.write("plugs/off/.mcp.json", #"{"mcpServers":{"never":\#(s)}}"#)
        let places = ["notes", "memory", "plain", "off"].map { #""\#($0)@m":[{"scope":"user","installPath":"\#(path(box, "plugs/\($0)"))"}]"# }
        try box.write(".claude/plugins/installed_plugins.json", #"{"version":2,"plugins":{\#(places.joined(separator: ","))}}"#)
        try box.write(".claude/settings.json", #"{"env":{"K":"SECRET-s"},"enabledPlugins":{"notes@m":true,"memory@m":true,"plain@m":true,"off@m":false},"hooks":{"PreToolUse":[{"matcher":"mcp__maps__.*"}]}}"#)
    }

    func testTheListHasEveryServerByNameAndNothingElse() throws {
        let box = try box()
        try setUpServers(box)
        let list = ToolServers(env: box.env).list(for: path(box, "Code/shop"), chosen: ["maps", "removed"])
        XCTAssertEqual(list.map(\.name), [
            "local", "maps", "plugin:memory:inline", "plugin:memory:recall", "plugin:notes:search", "plugin:plain:only", "project", "removed", "tickets",
        ])
        XCTAssertEqual(list.filter { !$0.process }.map(\.name), ["plugin:memory:inline", "removed", "tickets"])
        XCTAssertNil(list.first { $0.name == "removed" }?.from)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(list), as: UTF8.self).contains("SECRET"))
        // Nor does anything Spillover writes.
        try FolderServers(env: box.env).set(folder: path(box, "Code"), leaveOut: list.map(\.name))
        _ = try plan(box, "Code", ["-c"])
        let files = FileManager.default.enumerator(at: box.env.paths.root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        XCTAssertFalse(files.isEmpty)
        for file in files { XCTAssertFalse(box.read(file).contains("SECRET"), file.path) }
        // Another folder's own server is not this folder's.
        XCTAssertFalse(ToolServers(env: box.env).list(for: path(box, "Code/wallet")).contains { $0.name == "local" })
    }

    func testAServerThatHooksNeedComesWithAWarning() throws {
        let box = try box()
        try setUpServers(box)
        try box.write("plugs/memory/hooks/hooks.json", #"{"hooks":{"Stop":[]}}"#)
        let warnings = Dictionary(uniqueKeysWithValues: ToolServers(env: box.env).list(for: path(box, "Code")).map { ($0.name, $0.warning) })
        XCTAssertTrue(try XCTUnwrap(warnings["plugin:notes:search"] ?? nil).contains("point Claude to this server's tools"))
        XCTAssertTrue(try XCTUnwrap(warnings["plugin:memory:recall"] ?? nil).contains("keep running"))
        XCTAssertEqual(warnings["maps"] ?? nil, "A hook in your settings points Claude to this server's tools.")
        for quiet in ["plugin:plain:only", "tickets", "project"] { XCTAssertNil(warnings[quiet] ?? nil, quiet) }
        // A longer name is another server.
        XCTAssertFalse(ToolServers.names("map", in: "mcp__maps__find"))
        XCTAssertFalse(ToolServers.names("maps", in: "mcp__maps-old__find"))
        XCTAssertTrue(ToolServers.names("claude.ai Mail", in: "mcp__claude_ai_Mail"))
    }

    func testAnAccountThatSharesPluginsAndServersListsThem() throws {
        let box = try box()
        try setUpServers(box)
        let work = try ProfileStore(env: box.env).create(displayName: "Work"), sharing = ProfileSharing(env: box.env)
        try RouteStore(env: box.env).set(folder: path(box, "Code"), profileId: work.id, knownProfileIDs: [work.id])
        XCTAssertEqual(ToolServers(env: box.env).list(for: path(box, "Code")).map(\.name), ["project"])
        for item in ["plugins", ProfileSharing.mcpServers] { try sharing.share(item, from: .builtInDefault(), to: work) }
        XCTAssertEqual(
            ToolServers(env: box.env).list(for: path(box, "Code")).map(\.name),
            ["maps", "plugin:memory:inline", "plugin:memory:recall", "plugin:notes:search", "plugin:plain:only", "project", "tickets"])
    }

    // MARK: State

    func testTheStateListsTheFolderAndWhatItLeavesOut() throws {
        let box = try box()
        try FolderServers(env: box.env).set(folder: path(box, "Code/shop"), leaveOut: ["maps"])
        let state = StateReport.build(env: box.env, sessions: [], also: [path(box, "Code/shop/api"), path(box, "Code")])
        XCTAssertEqual(state.folders.first { $0.path == path(box, "Code/shop") }?.leftOutServers?.own, true)
        XCTAssertEqual(state.folders.first { $0.path == path(box, "Code/shop/api") }?.leftOutServers?.leaveOut, ["maps"])
        XCTAssertNil(state.folders.first { $0.path == path(box, "Code") }?.leftOutServers)
    }

    // MARK: The real Claude

    func testTheRealClaudeDoesNotStartTheServersAndStillRunsTheHooks() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else { throw XCTSkip("no python3 here") }
        // The tests' own build folder: the bundle's on Linux, the one around the bundle on a Mac.
        let bundle = Bundle(for: FolderServersTests.self).bundleURL
        let build = try XCTUnwrap(
            [bundle, bundle.deletingLastPathComponent()].first { folder in
                ["spillover", "spillover-launch"].allSatisfy { FileManager.default.isExecutableFile(atPath: folder.appendingPathComponent($0).path) }
            }, "the commands are built with the tests")
        let check = SystemCommandRunner().run(
            "/usr/bin/python3", [root.appendingPathComponent("scripts/left-out-servers-check.py").path, build.path], env: nil, timeout: 400)
        if check.status == 77 { throw XCTSkip("Claude Code is not installed") }
        XCTAssertEqual(check.status, 0, check.stdout + check.stderr)
    }
}
