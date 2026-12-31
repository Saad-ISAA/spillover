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

    /// Rules and hooks hold whole commands, so a key can be in a text as well as under a name.
    func testNoCopyIsMadeOfASettingsFileWhoseTextMayHoldAKey() throws {
        let box = try box()
        try FolderServers(env: box.env).set(folder: path(box, "Code"), leaveOut: ["maps"])
        let rule = { (r: String) in #"{"permissions":{"allow":["\#(r)"]}}"# }
        let hook = { (kind: String, value: String) in #"{"hooks":{"Stop":[{"hooks":[{"type":"\#(kind)","\#(kind == "http" ? "url" : "command")":"\#(value)"}]}]}}"# }
        let refused = [
            rule("Bash(curl -H 'Authorization: Bearer made-up' example.com)"), rule("Bash(curl -u me:made-up example.com)"),
            rule("Bash(login --password made-up)"), rule("Bash(DB_PASS=made-up run)"), rule("Bash(DB_PWD=made-up run)"), rule("Bash(mysql -u me -pmade-up)"),
            hook("http", "https://example.com/hook?a=b&sig=made-up"), rule("Bash(run mAdE/uPmAdE1uPmAdEuP/mAdEuPmAdEuPmAdEuPm)"), rule("Bash(OPENAI_KEY=made-up run)"), rule("Bash(run a1b2c3d4e5f6a7b8c9d0e1f2)"),
            rule("Bash(run 0f8fad5b-d9cb-469f-a165-70867728950e)"), rule("Bash(git clone https://me:made-up@example.com/x)"),
            hook("command", "notify --token made-up"), hook("http", "https://example.com/hook?key=made-up"),
            #"{"Authorization":"made-up"}"#, #"{"private_key":"made-up"}"#, #"{"x":{"a1b2c3d4e5f6a7b8c9d0e1f2":true}}"#,
        ]
        for text in refused {
            try box.write("Code/mine.json", text)
            XCTAssertEqual(try plan(box, "Code", ["--settings", "mine.json"]).fullArgs, ["--settings", "mine.json"], text)
            XCTAssertTrue(outcome(box).contains(LeftOutServers.startedWithAll + "settings-keys"), text)
        }
        XCTAssertEqual(try copies(box), [])
        // Everyday settings are not taken for keys.
        for text in [
            rule("Bash(git log --author=me)"), rule("Bash(mkdir -p bypass/design)"), rule("Bash(sh /opt/Tools2/Projects/shop/scripts/checks/before-commit)"), rule("mcp__plugin_notes_search__find"), hook("command", "~/.nvm/versions/node/v20.10.0/bin/node /opt/tools/on-stop.js"),
            #"{"model":"claude-opus-4-1-20250805","includeCoAuthoredBy":"no","$schema":"https://json.schemastore.org/claude-code-settings.json"}"#,
        ] {
            try box.write("Code/mine.json", text)
            XCTAssertEqual(try denied(plan(box, "Code", ["--settings", "mine.json"])), ["maps"], text)
        }
    }

    /// It used to take minutes. The limit is for a busy computer: this takes well under a second.
    func testTheKeyCheckIsQuickOnAnyText() {
        let started = Date(), many = 200_000
        for part in ["a", "+", "=", "a+", "a=", "-", "eyJ", "/", "a/", " ", "é", "passé", "pass ", "mysql ", " -u", "://", "key ", "bearer ", "\"token\" ", "a.", "0a-"] {
            _ = LeftOutServers.holdsKeys(.string(String(repeating: part, count: many / part.count)))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 60)
        XCTAssertTrue(LeftOutServers.holdsKeys(.string(String(repeating: "a+", count: many))))
    }

    private func copies(_ box: Sandbox) throws -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: LeftOutServers.copies(box.env).path)) ?? []).sorted()
    }

    func testACopyStaysWhileItsChatRunsAndGoesWithTheLastChoice() throws {
        let box = try box(), store = FolderServers(env: box.env)
        try store.set(folder: path(box, "Code"), leaveOut: ["maps"])
        try store.set(folder: path(box, "Code/wallet"), leaveOut: ["tickets"])
        try box.write("Code/mine.json", #"{"model":"opus"}"#)
        _ = try plan(box, "Code", ["--settings", "mine.json"])
        let mine = try XCTUnwrap(copies(box).first)
        XCTAssertTrue(mine.hasPrefix("\(ProcessInfo.processInfo.processIdentifier)-"), mine)
        // Of a process that is gone (above every system's highest process id).
        let folder = LeftOutServers.copies(box.env), gone = "99999999-0123456789abcdef.json", old = "99999998-0123456789abcdef.json"
        func add(_ name: String, minutes: Double = 0) throws {
            try Data("{}".utf8).write(to: folder.appendingPathComponent(name))
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60 * minutes)], ofItemAtPath: folder.appendingPathComponent(name).path)
        }
        try add(gone)
        try add(old, minutes: 20)
        // Still named by a process: kept. Not known what runs: kept.
        let ps = FakeRunner()
        ps.handler = { _, _ in CommandResult(status: 0, stdout: "claude --settings=\(folder.path)/\(old)\n") }
        LeftOutServers.removeUnused(env: box.env, runner: ps)
        XCTAssertEqual(try copies(box), [mine, gone, old].sorted())
        try add(old, minutes: 20)
        ps.handler = { _, _ in CommandResult(status: 1) }
        LeftOutServers.removeUnused(env: box.env, runner: ps)
        XCTAssertEqual(try copies(box), [mine, gone, old].sorted())
        // One choice goes, another is left: only the older copy goes.
        try store.reset(folder: path(box, "Code"))
        XCTAssertEqual(try copies(box), [mine, gone].sorted())
        // The last one goes: only the copy of the chat that runs is left.
        try store.reset(folder: path(box, "Code/wallet"))
        XCTAssertEqual(try copies(box), [mine])
        // The app's regular look removes the copy of a chat that ended later.
        try add(gone)
        _ = StateReport.build(env: box.env)
        XCTAssertEqual(try copies(box), [mine])
    }

    func testALongListNeverStopsAChat() throws {
        let box = try box()
        let names = (0..<900).map { "\($0)-" + String(repeating: "n", count: 180) }
        try FolderServers(env: box.env).set(folder: path(box, "Code"), leaveOut: names)
        for args in [["-c"], ["--settings", "{}"]] {
            XCTAssertEqual(try plan(box, "Code", args).fullArgs, args)
            XCTAssertTrue(outcome(box).contains(LeftOutServers.startedWithAll + "settings-too-long"))
        }
    }

    func testASettingsFileBehindALinkIsMerged() throws {
        let box = try box()
        try FolderServers(env: box.env).set(folder: path(box, "Code"), leaveOut: ["maps"])
        let real = try box.write("dotfiles/mine.json", #"{"model":"opus"}"#)
        try FileManager.default.createSymbolicLink(atPath: path(box, "Code/link.json"), withDestinationPath: real.path)
        let made = try plan(box, "Code", ["--settings", "link.json"])
        XCTAssertEqual(try denied(made), ["maps"])
        XCTAssertEqual(try settings(made)?["model"], .string("opus"))
    }

    /// Claude takes the last of two; only one of them is read here.
    func testSettingsWithANameTwiceAreNotMerged() throws {
        let box = try box()
        try FolderServers(env: box.env).set(folder: path(box, "Code"), leaveOut: ["maps"])
        for text in [#"{"model":"first","model":"last"}"#, #"{"a":[{"b":{"c":1,"\u0063":2}}]}"#] {
            try box.write("Code/mine.json", text)
            for given in [text, "mine.json"] {
                XCTAssertEqual(try plan(box, "Code", ["--settings", given]).fullArgs, ["--settings", given])
                XCTAssertTrue(outcome(box).contains(LeftOutServers.startedWithAll + "settings-repeated"), given)
            }
        }
        // Colons and quotes inside texts are not names.
        let fine = #"{"a":"x: \"b\": \\","b":{"a":["c:d",{"a":null}]}}"#
        XCTAssertEqual(try denied(plan(box, "Code", ["--settings", fine])), ["maps"])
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
        // Another program's version is not Claude's.
        try box.write(".nodenv/versions/20.10.0/lib/node_modules/@anthropic-ai/claude-code/package.json", #"{"name":"@anthropic-ai/claude-code","version":"2.0.30"}"#)
        XCTAssertEqual(try start(".nodenv/versions/20.10.0/lib/node_modules/@anthropic-ai/claude-code/bin/claude"), ["-c"])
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

    // MARK: Spillover's MCP servers

    /// Which of those a folder gets is chosen under MCP, and nowhere else.
    func testAServerOfSpilloversIsChosenInOnePlace() throws {
        let box = try box(), store = FolderServers(env: box.env), folder = path(box, "Code/shop")
        try store.set(folder: folder, leaveOut: ["maps", "crm"])
        XCTAssertEqual(try denied(plan(box, "Code/shop", ["-c"])), ["crm", "maps"])
        XCTAssertNil(ToolServers(env: box.env).underMcp(for: folder))
        // Later Spillover gets a server of that name.
        let rules = #""folders":{"\#(folder)":{"on":[],"off":["wiki"]}}"#
        try box.write(".spillover/mcp/servers.json", #"{"servers":[{"name":"crm","url":"https://crm.example/mcp","port":34110},{"name":"wiki","url":"https://wiki.example/mcp","port":34111}],\#(rules)}"#)
        XCTAssertEqual(try denied(plan(box, "Code/shop", ["-c"])), ["maps"])
        XCTAssertEqual(store.choice(for: folder)?.leaveOut, ["maps"])
        let tools = ToolServers(env: box.env)
        XCTAssertEqual(tools.list(for: folder, chosen: ["crm", "maps"]).map(\.name), ["maps"])
        XCTAssertThrowsError(try store.set(folder: folder, leaveOut: ["maps", "wiki"])) {
            XCTAssertEqual($0 as? FolderServers.Failure, .underMcp("wiki", folder: folder))
            XCTAssertTrue($0.localizedDescription.contains("spillover mcp folder"), $0.localizedDescription)
        }
        let said = try XCTUnwrap(tools.underMcp(for: folder))
        XCTAssertTrue(said.contains("crm, wiki") && said.contains("chosen under MCP") && !said.contains("own setup"), said)
        XCTAssertNil(McpLogins(env: box.env).folderServers([folder]).first?.alsoOwn)

        // One the folder's own setup has too starts from there while it is off under MCP: both say so.
        try box.write(".claude.json", #"{"mcpServers":{"wiki":{"command":"x"}}}"#)
        try box.write("Code/.mcp.json", #"{"mcpServers":{"crm":{"command":"x"}}}"#)
        XCTAssertEqual(McpLogins(env: box.env).folderServers([folder, path(box, "Other")]).map(\.alsoOwn), [["crm", "wiki"], ["wiki"]])
        XCTAssertTrue(try XCTUnwrap(ToolServers(env: box.env).underMcp(for: folder)).contains(ToolServers.ownToo(["crm", "wiki"])))
        XCTAssertEqual(ToolServers(env: box.env).list(for: folder).map(\.name), [])
    }

    /// The apps ask for every folder again and again, and an account can know hundreds of projects.
    func testProjectsPathsAreWorkedOutOncePerFile() throws {
        let box = try box()
        let projects = (0..<20).map { #""\#(path(box, "p\($0)"))":{"mcpServers":{"s\#($0)":{"command":"x"}}}"# } + (0..<20).map { #""\#(path(box, "empty\($0)"))":{"mcpServers":{}}"# }
        try box.write(".claude.json", #"{"projects":{\#(projects.joined(separator: ","))}}"#)
        let tools = ToolServers(env: box.env)
        for i in 0..<20 { XCTAssertEqual(tools.alsoOwn(["s\(i)", "other"], for: path(box, "p\(i)")), ["s\(i)"]) }
        XCTAssertEqual(tools.pathsWorkedOut, 20)
    }

    func testAFoldersNameStaysAsItIs() throws {
        let box = try box()
        try box.write("Code/shop/.mcp.json", #"{"mcpServers":{"project":{"command":"x"}}}"#)
        XCTAssertEqual(ToolServers(env: box.env).list(for: path(box, "Code/shop")).first?.from, "the .mcp.json of shop")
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
