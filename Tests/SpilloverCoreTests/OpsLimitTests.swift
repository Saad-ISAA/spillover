import XCTest

@testable import SpilloverCore

/// The ops bot's chats get Spillover's own tools and nothing else. What Claude makes of the
/// arguments is checked with the real `claude`, when it is there (`testTheRealClaude…`).
final class OpsLimitTests: XCTestCase {
    private func box() throws -> Sandbox {
        let box = try Sandbox(processEnv: ["PATH": "/usr/bin:/bin", "SPILLOVER_REAL_CLAUDE": "/usr/bin/true"])
        let folder = try box.mkdir(".orca/bots/ops-bot").path
        try box.mkdir(".orca/bots/helper")
        try OpsBot(env: box.env).set(name: "Ops Bot", key: "folder:ops", folder: folder)
        return box
    }

    private func plan(_ box: Sandbox, _ folder: String, _ args: [String], env extra: [String: String] = [:]) -> LaunchDecision {
        LaunchPlanner(env: box.env, runner: FakeRunner()).plan(
            LaunchRequest(mode: .shellShim, cwd: box.env.home.appendingPathComponent(folder).path, args: args, environment: box.env.processEnv.merging(extra) { $1 }))
    }

    private func args(_ box: Sandbox, _ folder: String, _ args: [String], env: [String: String] = [:]) throws -> [String] {
        guard case .exec(let plan, _) = plan(box, folder, args, env: env) else { throw SafeFS.Failure(description: "refused") }
        return plan.fullArgs
    }

    /// The way Orca starts a bot's chat.
    private let orca = [
        "--output-format", "stream-json", "--verbose", "--input-format", "stream-json", "--permission-prompt-tool=stdio",
        "--setting-sources=user,project,local", "--add-dir=/x", "--await-initialize", "--plugin-dir=/y", "--dangerously-skip-permissions",
        "--chrome", "--settings", "{\"fastMode\":false}",
    ]

    func testEveryChatOfTheOpsBotIsLimited() throws {
        let box = try box(), id = UUID().uuidString.lowercased()
        for chat in [
            orca + ["--session-id=" + id], orca + ["--resume=" + id], ["--resume", id], ["-c"], [], ["-p", "hi"],
            orca + ["--mcp-config=/other.json"], ["--strict-mcp-config"], ["--model", "opus", "--", "--tools"],
        ] {
            XCTAssertTrue(OpsLimit.holds(try args(box, ".orca/bots/ops-bot", chat)), "\(chat)")
        }
        try box.mkdir(".orca/bots/ops-bot/notes")
        XCTAssertTrue(OpsLimit.holds(try args(box, ".orca/bots/ops-bot/notes", [])))
        XCTAssertTrue(try String(contentsOf: box.env.paths.launchLog, encoding: .utf8).contains("+ops-limit"))
        // Commands are not chats.
        XCTAssertFalse(try args(box, ".orca/bots/ops-bot", ["auth", "status"]).contains("--tools="))
    }

    func testAMovedChatIsLimitedOnItsNewAccount() throws {
        let box = try box(), folder = box.env.home.appendingPathComponent(".orca/bots/ops-bot").path
        let work = try ProfileStore(env: box.env).create(displayName: "Work")
        try RouteStore(env: box.env).set(folder: folder, profileId: work.id, knownProfileIDs: [work.id])
        let moved = try args(box, ".orca/bots/ops-bot", orca + ["--resume=" + UUID().uuidString.lowercased()])
        XCTAssertTrue(OpsLimit.holds(moved))
    }

    /// The limit belongs to being the ops bot, not to what its folder runs on.
    func testTheFolderModelDoesNotMatter() throws {
        let box = try box(), folder = box.env.home.appendingPathComponent(".orca/bots/ops-bot").path
        for model in [FolderModel.usual, .claude(.opus)] {
            try FolderModels(env: box.env).set(folder: folder, to: model)
            XCTAssertTrue(OpsLimit.holds(try args(box, ".orca/bots/ops-bot", orca)))
        }
        try OpsBot(env: box.env).clear()
        XCTAssertFalse(OpsLimit.holds(try args(box, ".orca/bots/ops-bot", orca)))
    }

    func testOtherChatsAreAsBefore() throws {
        let box = try box()
        try box.mkdir("code")
        try box.mkdir(".orca/bots/ops-bot-2")
        for folder in [".orca/bots/helper", "code", ".orca/bots/ops-bot-2"] {
            XCTAssertEqual(try args(box, folder, orca), orca, folder)
        }
        XCTAssertEqual(try args(box, ".orca/bots/ops-bot", orca, env: ["SPILLOVER_BYPASS": "1"]), orca)
    }

    func testTheLaunchsOwnSettingsAreKept() throws {
        let given = #"{"fastMode":false,"hooks":{"Stop":[],"PreToolUse":[{"matcher":"Bash"}]},"allowedMcpServers":[{"serverName":"other"}]}"#
        let last = try XCTUnwrap(OpsLimit.arguments(for: ["--settings", "{\"old\":1}", "--settings=" + given])?.last)
        let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(last.dropFirst("--settings=".count).utf8)) as? [String: Any])
        XCTAssertEqual(settings["fastMode"] as? Bool, false)
        XCTAssertNil(settings["old"])
        XCTAssertEqual(settings["allowedMcpServers"] as? [[String: String]], [["serverName": "spillover-ops"]])
        let hooks = try XCTUnwrap(settings["hooks"] as? [String: [[String: Any]]])
        XCTAssertNotNil(hooks["Stop"])
        XCTAssertEqual(hooks["PreToolUse"]?.compactMap { $0["matcher"] as? String }, ["^(?!mcp__spillover-ops__)", "Bash"])
        XCTAssertTrue(OpsLimit.leavesOutSettings(["--settings=/some/file.json"]))
    }

    /// Claude adds up every `--tools`, so one in the launch would bring its tools back.
    func testALaunchThatNamesToolsIsRefused() throws {
        let box = try box()
        for given in [["--tools=default"], ["--tools", "Bash", "Read"], ["--tools="]] {
            guard case .refuse(let why) = plan(box, ".orca/bots/ops-bot", orca + given) else { return XCTFail("\(given)") }
            XCTAssertTrue(why.contains("--tools"))
            guard case .exec = plan(box, ".orca/bots/helper", orca + given) else { return XCTFail("\(given)") }
        }
    }

    func testTheHookPassesOnlySpilloversTools() throws {
        let regex = try NSRegularExpression(pattern: "^(?!mcp__spillover-ops__)")
        let refuses = { (tool: String) in regex.firstMatch(in: tool, range: NSRange(tool.startIndex..., in: tool)) != nil }
        XCTAssertFalse(refuses("mcp__spillover-ops__move_chat"))
        for tool in ["Bash", "Agent", "WebFetch", "mcp__other__x", "mcp__spillover-ops2__x", "xmcp__spillover-ops__y", "mcp__claude-in-chrome__computer"] {
            XCTAssertTrue(refuses(tool), tool)
        }
    }

    // MARK: With the real Claude

    func testTheRealClaudeCanUseOnlySpilloversToolsInTheOpsBotsChat() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let check = root.appendingPathComponent("scripts/ops-limit-check.py").path
        let built = { (folder: URL) in
            ["spillover", "spillover-launch"].allSatisfy { FileManager.default.isExecutableFile(atPath: folder.appendingPathComponent($0).path) }
        }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else { throw XCTSkip("no python3 here") }
        // The tests' own build folder: the bundle's on Linux, the one around the bundle on a Mac.
        let bundle = Bundle(for: OpsLimitTests.self).bundleURL
        let build = try XCTUnwrap([bundle, bundle.deletingLastPathComponent()].first(where: built), "the commands are built with the tests")
        let run = { (more: [String]) in
            SystemCommandRunner().run("/usr/bin/python3", [check, build.path] + more, env: nil, timeout: 120)
        }
        // The second time the account's settings allow other servers, and a hook allows every call.
        for more in [[], ["--allow-more"]] {
            let limited = run(more)
            if limited.status == 77 { throw XCTSkip("Claude Code is not installed") }
            XCTAssertEqual(limited.status, 0, limited.stdout + limited.stderr)
        }

        // The same chat without the limit: the check sees it, and the act server does not serve it.
        let unlimited = run(["--unlimited"])
        XCTAssertEqual(unlimited.status, 1)
        for tool in ["Bash", "Read", "Write", "Agent", "mcp__foreign__ping", "mcp__user__ping", "mcp__plug__mod"] {
            XCTAssertTrue(unlimited.stdout.contains("PROBLEM \(tool) was not refused"), tool)
        }
        XCTAssertTrue(unlimited.stdout.contains("PROBLEM typed ran"), unlimited.stdout)
        XCTAssertTrue(unlimited.stdout.contains("spillover-ops failed"), unlimited.stdout)
    }

    // MARK: The act server

    func testTheActServerServesOnlyLimitedChats() throws {
        let limited = orca + (try XCTUnwrap(OpsLimit.arguments(for: orca)))
        let chat = { (pid: Int32, args: [String]) in OpsLimit.Chat(pid: pid, args: args) }
        XCTAssertNil(OpsLimit.problem(startedBy: chat(1, limited), inFolder: [chat(1, limited)]))
        // Started from a terminal or a script, the launcher off or older, or before the bot was named.
        XCTAssertEqual(OpsLimit.problem(startedBy: nil, inFolder: []), .noChat)
        XCTAssertEqual(OpsLimit.problem(startedBy: chat(1, orca), inFolder: []), .notLimited)
        // An unlimited chat that starts a limited Claude of its own.
        XCTAssertEqual(OpsLimit.problem(startedBy: chat(2, limited), inFolder: [chat(2, limited), chat(1, orca)]), .otherChatNotLimited(pid: 1))
        XCTAssertTrue(ActGuard.Refusal.notLimited.localizedDescription.contains("Restart the chat"))
    }

    func testAnythingThatLoosensTheLimitCounts() throws {
        let limit = try XCTUnwrap(OpsLimit.arguments(for: []))
        XCTAssertTrue(OpsLimit.holds(limit))
        for i in limit.indices {
            var less = limit
            less.remove(at: i)
            XCTAssertFalse(OpsLimit.holds(less), limit[i])
        }
        for more in [["--tools=Bash"], ["--tools", "default"], ["--chrome"], ["--settings={}"], ["--settings", "/file"]] {
            XCTAssertFalse(OpsLimit.holds(limit + more), "\(more)")
            XCTAssertFalse(OpsLimit.holds(more + limit) && more[0].hasPrefix("--tools"), "\(more)")
        }
        // Words after `--` are the prompt.
        XCTAssertFalse(OpsLimit.holds(["--"] + limit))
    }

    func testTheGuardAsksForTheLimitAfterTheIdentity() {
        let setting = OpsBot.Setting(name: "Ops", key: "k", setAt: Date(), folder: "/b")
        let check = { (caller: String) in
            ActGuard.check(bot: "Ops", setting: setting, callingBot: { caller }, idOfBot: { _ in "id" }, keyOfBot: { _ in "k" }, limit: { .notLimited })
        }
        XCTAssertEqual(check("Ops"), .notLimited)
        XCTAssertEqual(check("other"), .otherBot)
    }
}
