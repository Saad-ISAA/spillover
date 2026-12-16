import Foundation
import XCTest

@testable import SpilloverCore

/// What a folder's chats run on: the setting and its file, which folder it comes from, what a
/// launch does with it, and the ops bot's use of it. Nothing outside the test home is read.
final class FolderModelsTests: XCTestCase {
    private let orcaArgs = ["--output-format", "stream-json", "--model=claude-opus-5-5", "--add-dir=/x"]

    /// A home with two providers and a Quick tier, and a gateway that answers or not.
    private func gatewayBox(answering: Bool = true) throws -> (Sandbox, FakeRunner) {
        let box = try Sandbox(processEnv: ["PATH": "/usr/bin:/bin", "SPILLOVER_REAL_CLAUDE": "/usr/bin/true"])
        let delegates = Delegates(env: box.env)
        try delegates.addProvider(name: "selfhosted", kind: .openai, baseURL: "http://127.0.0.1:9999/v1", models: ["day-a", "day-b"])
        try delegates.addProvider(name: "cloud", kind: .openai, baseURL: "https://cloud.example.com/v1", models: ["night-a", "night-b"])
        try delegates.setTier(.quick, models: ["day-a", "day-b"], night: ["night-a", "night-b"], claude: .haiku)
        try delegates.setKey("selfhosted", key: "provider-secret")
        let runner = FakeRunner()
        if answering { runner.gateway(in: delegates.folder.path) }
        runner.handler = { exe, _ in CommandResult(status: exe.hasSuffix("curl") && answering ? 0 : 7) }
        return (box, runner)
    }

    private func plan(
        _ box: Sandbox, _ runner: CommandRunning = FakeRunner(), _ folder: String, _ args: [String] = [],
        mode: LaunchMode = .shellShim, env extra: [String: String] = [:]
    ) throws -> LaunchPlan {
        let environment = box.env.processEnv.merging(extra) { $1 }
        let decision = LaunchPlanner(env: box.env, runner: runner).plan(LaunchRequest(mode: mode, cwd: folder, args: args, environment: environment))
        guard case .exec(let plan, _) = decision else {
            XCTFail("refused: \(decision)")
            throw SafeFS.Failure(description: "refused")
        }
        return plan
    }

    private func models(_ plan: LaunchPlan) -> [String] { plan.extraArgs.filter { $0.hasPrefix("--model") } }
    private func launch(_ box: Sandbox) -> String { LaunchLog(env: box.env).tail(1).first ?? "" }
    private var fileName: String { ".spillover/folder-models.json" }

    // MARK: The setting

    func testTheNearestFolderWinsAndAsUsualIsASettingOfItsOwn() throws {
        let box = try Sandbox()
        let store = FolderModels(env: box.env)
        let parent = try box.mkdir("code").path, child = try box.mkdir("code/app").path, deep = try box.mkdir("code/app/src").path
        XCTAssertNil(store.choice(for: child))
        try store.set(folder: parent, to: .claude(.haiku))
        XCTAssertEqual(store.choice(for: deep), .init(model: .claude(.haiku), folder: parent, viaMainRepository: false))
        try store.set(folder: child, to: .usual)
        XCTAssertEqual(store.choice(for: deep), .init(model: .usual, folder: child, viaMainRepository: false))
        XCTAssertEqual(store.choice(for: parent)?.model, .claude(.haiku))
        XCTAssertNil(store.choice(for: try box.mkdir("code-two").path))
        XCTAssertTrue(try store.reset(folder: child))
        XCTAssertFalse(try store.reset(folder: child))
        XCTAssertEqual(store.choice(for: deep)?.folder, parent)
        // A folder that is gone can still be reset, not set.
        try FileManager.default.removeItem(atPath: parent)
        XCTAssertThrowsError(try store.set(folder: parent, to: .usual))
        XCTAssertTrue(try store.reset(folder: parent))
        XCTAssertNil(store.choice(for: deep))
    }

    func testAWorktreeFollowsItsMainRepositoryAsForAccounts() throws {
        let box = try Sandbox()
        let main = try box.mkdir("repos/app")
        try box.mkdir("repos/app/.git/worktrees/wt")
        try box.write("repos/app/.git/worktrees/wt/commondir", "../..\n")
        let worktree = try box.mkdir("orca/workspaces/app/wt")
        try box.write("orca/workspaces/app/wt/.git", "gitdir: \(main.path)/.git/worktrees/wt\n")
        try box.write("repos/app/.git/worktrees/wt/gitdir", worktree.path + "/.git\n")
        let store = FolderModels(env: box.env)
        try store.set(folder: main.path, to: .claude(.sonnet))
        XCTAssertEqual(store.choice(for: worktree.path), .init(model: .claude(.sonnet), folder: main.path, viaMainRepository: true))
        try store.set(folder: worktree.path, to: .usual)
        XCTAssertEqual(store.choice(for: worktree.path), .init(model: .usual, folder: worktree.path, viaMainRepository: false))
    }

    func testTheFileIsItsOwnOwnerOnlyAndKeepsWhatItDoesNotKnow() throws {
        let box = try Sandbox()
        let store = FolderModels(env: box.env)
        let a = try box.mkdir("a").path, b = try box.mkdir("b").path
        try box.write(fileName, """
            {"version": 1, "later": {"x": [1, 2.5, null]}, "folders": [
              {"folder": "\(a)", "runsOn": "haiku", "note": "kept"}, {"folder": "\(b)", "runsOn": "something-newer"}]}
            """, mode: 0o600)
        // A value this version does not know is Claude as usual, and stays in the file.
        XCTAssertEqual(store.choice(for: b)?.model, .usual)
        try store.set(folder: a, to: .claude(.opus))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: store.file)) as? [String: Any])
        XCTAssertEqual((json["later"] as? [String: Any])?["x"] as? NSArray, [1, 2.5, NSNull()] as NSArray)
        let rows = try XCTUnwrap(json["folders"] as? [[String: Any]])
        XCTAssertEqual(rows.first { $0["folder"] as? String == a }?["note"] as? String, "kept")
        XCTAssertEqual(rows.first { $0["folder"] as? String == a }?["runsOn"] as? String, "opus")
        XCTAssertEqual(rows.first { $0["folder"] as? String == b }?["runsOn"] as? String, "something-newer")
        XCTAssertEqual(SafeFS.permissions(of: store.file), 0o600)
        XCTAssertFalse(FileManager.default.fileExists(atPath: box.env.paths.routesFile.path), "routes.json is not touched")
    }

    func testAFileThatCannotBeTrustedMeansClaudeAsUsualAndIsNotOverwritten() throws {
        let (box, runner) = try gatewayBox()
        let store = FolderModels(env: box.env)
        let folder = try box.mkdir("p").path
        let tier = #"{"version": 1, "folders": [{"folder": "\#(folder)", "runsOn": "tier:quick"}]}"#
        let broken: [(String, UInt16)] = [
            ("not json", 0o600), ("[]", 0o600), (#"{"folders": []}"#, 0o600), (tier.replacingOccurrences(of: "1", with: "2"), 0o600),
            (#"{"version": 1, "folders": [{"folder": "\#(folder)"}]}"#, 0o600),
            (tier.replacingOccurrences(of: "}]}", with: #"}, {"folder": "relative", "runsOn": "haiku"}]}"#), 0o600), (tier, 0o666), (tier, 0o620),
        ]
        for (text, mode) in broken {
            try box.write(fileName, text, mode: mode)
            XCTAssertNil(store.choice(for: folder), text)
            XCTAssertNotNil(store.problem, text)
            let p = try plan(box, runner, folder, orcaArgs)
            XCTAssertEqual(models(p), [], text)
            XCTAssertNil(p.environment["ANTHROPIC_BASE_URL"], text)
            XCTAssertThrowsError(try store.set(folder: folder, to: .claude(.haiku)), text)
            XCTAssertEqual(box.read(store.file), text)
            XCTAssertTrue(Doctor(env: box.env, keychain: nil).run().contains { $0.id == "folder-models" && $0.status == .failure })
            XCTAssertNotNil(StateReport.build(env: box.env, sessions: []).folderModelsProblem)
        }
        // The same text, trusted: the tier applies.
        try box.write(fileName, tier, mode: 0o600)
        XCTAssertEqual(store.choice(for: folder)?.model, .tier(.quick))
        XCTAssertNil(store.problem)
        // A Spillover folder others can write to: they could have put any file there.
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o777)], ofItemAtPath: box.env.paths.root.path)
        XCTAssertNil(store.choice(for: folder))
    }

    // MARK: Launching

    func testNoFolderHasASettingByDefault() throws {
        let (box, runner) = try gatewayBox()
        let p = try plan(box, runner, try box.mkdir("p").path, orcaArgs, env: ["ANTHROPIC_API_KEY": "account-key"])
        XCTAssertEqual(p.extraArgs, [])
        XCTAssertEqual(p.environment["ANTHROPIC_API_KEY"], "account-key")
        XCTAssertEqual(runner.calls.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: FolderModels(env: box.env).file.path))
    }

    func testAPinnedClaudeModelIsTheLastModelAndTouchesNothingOfTheGateway() throws {
        let (box, runner) = try gatewayBox()
        let folder = try box.mkdir("p").path
        for m in Delegates.ClaudeModel.allCases {
            try FolderModels(env: box.env).set(folder: folder, to: .claude(m))
            let p = try plan(box, runner, folder + "/sub", orcaArgs + ["--", "hello"], env: ["ANTHROPIC_API_KEY": "account-key"])
            XCTAssertEqual(p.fullArgs, orcaArgs + ["--model=\(m.rawValue)", "--", "hello"])
            XCTAssertEqual(p.environment["ANTHROPIC_API_KEY"], "account-key")
            XCTAssertNil(p.environment["ANTHROPIC_BASE_URL"])
            XCTAssertNil(p.environment["ANTHROPIC_MODEL"])
            XCTAssertTrue(launch(box).contains("+model:\(m.rawValue)"))
        }
        XCTAssertEqual(runner.calls.count, 0, "the gateway is not even asked")
        // Commands, and a launch that skips Spillover, are left alone.
        XCTAssertEqual(try plan(box, runner, folder, ["auth", "status"]).extraArgs, [])
        XCTAssertEqual(try plan(box, runner, folder, ["edit-chrome-settings"], mode: .editorWrapper).extraArgs, [])
        XCTAssertEqual(try plan(box, runner, folder, orcaArgs, env: ["SPILLOVER_BYPASS": "1"]).extraArgs, [])
        XCTAssertEqual(models(try plan(box, runner, folder, ["--resume=11111111-2222"], mode: .editorWrapper)), ["--model=opus"])
        // A subfolder can go back.
        let sub = try box.mkdir("p/as-usual").path
        try FolderModels(env: box.env).set(folder: sub, to: .usual)
        XCTAssertEqual(try plan(box, runner, sub, orcaArgs).extraArgs, [])
    }

    func testATiersChatsRunOnTheGatewayAndNoOtherChatDoes() throws {
        let (box, runner) = try gatewayBox()
        let folder = try box.mkdir("p").path
        try FolderModels(env: box.env).set(folder: folder, to: .tier(.quick))
        let account = ["ANTHROPIC_API_KEY": "account-key", "CLAUDE_CODE_OAUTH_TOKEN": "t", "ORCA_BOT_TOOLS_TOKEN": "tools"]
        let p = try plan(box, runner, folder, orcaArgs, env: account)
        let expected = try XCTUnwrap(Delegates(env: box.env, runner: runner).candidates(for: .quick).first)
        XCTAssertTrue(["day-a", "night-a"].contains(expected))
        XCTAssertEqual(p.args, orcaArgs)
        XCTAssertEqual(p.extraArgs.last, "--model=\(expected)")
        XCTAssertEqual(p.environment["ANTHROPIC_BASE_URL"], "http://127.0.0.1:\(Delegates.port)")
        XCTAssertEqual(p.environment["ANTHROPIC_MODEL"], expected)
        XCTAssertEqual(p.environment["ANTHROPIC_DEFAULT_OPUS_MODEL"], expected)
        XCTAssertEqual(p.environment["ENABLE_TOOL_SEARCH"], "false")
        XCTAssertNil(p.environment["ANTHROPIC_API_KEY"])
        XCTAssertNil(p.environment["CLAUDE_CODE_OAUTH_TOKEN"])
        XCTAssertEqual(p.environment["ORCA_BOT_TOOLS_TOKEN"], "tools")
        XCTAssertTrue(try XCTUnwrap(p.environment["ANTHROPIC_AUTH_TOKEN"]).hasPrefix("sk-spillover-"))
        XCTAssertFalse(p.environment.values.contains("provider-secret"))
        XCTAssertTrue(launch(box).contains("+gateway "))

        XCTAssertNotNil(try plan(box, runner, try box.mkdir("p/below").path).environment["ANTHROPIC_BASE_URL"])
        XCTAssertNil(try plan(box, runner, folder, ["auth", "status"]).environment["ANTHROPIC_BASE_URL"])
        XCTAssertNil(try plan(box, runner, folder, orcaArgs, env: ["SPILLOVER_BYPASS": "1"]).environment["ANTHROPIC_BASE_URL"])
        for other in [try box.mkdir("p-two").path, box.home.path] {
            let q = try plan(box, runner, other, orcaArgs, env: account)
            XCTAssertNil(q.environment["ANTHROPIC_BASE_URL"], other)
            XCTAssertEqual(q.environment["ANTHROPIC_API_KEY"], "account-key", other)
            XCTAssertEqual(models(q), [], other)
        }
    }

    /// A claude started from a tier chat's own shell, in a folder without the tier, must not take
    /// that folder's code to the gateway through the variables it inherits.
    func testAChatStartedFromATierChatElsewhereLeavesTheGateway() throws {
        let (box, runner) = try gatewayBox()
        let folder = try box.mkdir("p").path, other = try box.mkdir("other").path, pinned = try box.mkdir("pinned").path
        try FolderModels(env: box.env).set(folder: folder, to: .tier(.quick))
        try FolderModels(env: box.env).set(folder: pinned, to: .claude(.haiku))
        let inside = try plan(box, runner, folder).environment
        for elsewhere in [other, pinned] {
            for args in [[], ["auth", "status"]] {
                let env = try plan(box, runner, elsewhere, args, env: inside).environment
                XCTAssertEqual(env.filter { $0.key.hasPrefix("ANTHROPIC_") || $0.key.hasPrefix("SPILLOVER_GATEWAY") }, [:])
                XCTAssertNil(env["ENABLE_TOOL_SEARCH"])
            }
        }
        XCTAssertNotNil(try plan(box, runner, folder, env: inside).environment["ANTHROPIC_BASE_URL"])
        // Someone who points their own shell at an address keeps it.
        let own = ["ANTHROPIC_BASE_URL": "http://127.0.0.1:\(Delegates.port)", "ANTHROPIC_AUTH_TOKEN": "mine"]
        XCTAssertEqual(try plan(box, runner, other, env: own).environment["ANTHROPIC_AUTH_TOKEN"], "mine")
    }

    func testATierFallsBackToItsClaudeModelWhenTheGatewayIsDownOrDelegatingIsPaused() throws {
        let (down, deaf) = try gatewayBox(answering: false)
        let folder = try down.mkdir("p").path
        try FolderModels(env: down.env).set(folder: folder, to: .tier(.quick))
        let p = try plan(down, deaf, folder, orcaArgs, env: ["ANTHROPIC_API_KEY": "account-key"])
        XCTAssertEqual(models(p), ["--model=haiku"])
        XCTAssertNil(p.environment["ANTHROPIC_BASE_URL"])
        XCTAssertEqual(p.environment["ANTHROPIC_API_KEY"], "account-key")
        XCTAssertTrue(launch(down).contains("+gateway-down"))

        let (box, runner) = try gatewayBox()
        let paused = try box.mkdir("p").path
        let delegates = Delegates(env: box.env, runner: runner)
        try delegates.setTier(.quick, claude: .sonnet)
        try FolderModels(env: box.env).set(folder: paused, to: .tier(.quick))
        try delegates.pause()
        let q = try plan(box, runner, paused, orcaArgs)
        XCTAssertEqual(models(q), ["--model=sonnet"])
        XCTAssertNil(q.environment["ANTHROPIC_BASE_URL"])
        XCTAssertEqual(runner.calls.count, 0, "the gateway is not started")
        XCTAssertTrue(launch(box).contains("+gateway-paused"))
        XCTAssertTrue(box.read(delegates.logFile).contains("/p started on Claude's sonnet instead, because delegating is paused"))
        try delegates.resume()
        XCTAssertNotNil(try plan(box, runner, paused, orcaArgs).environment["ANTHROPIC_BASE_URL"])
    }

    // MARK: Coming back from the gateway

    /// Claude resumes a conversation on the model it last used unless it is given one. One begun
    /// on a gateway model would ask the account for a model Claude does not have.
    func testAResumedChatDoesNotAskTheAccountForAGatewayModel() throws {
        let (box, runner) = try gatewayBox()
        let folder = try box.mkdir("p").path
        let id = "11111111-2222-3333-4444-555555555555"
        func transcript(_ models: [String]) throws {
            let lines = models.map { #"{"type":"assistant","isSidechain":false,"message":{"role":"assistant","model":"\#($0)","content":[]}}"# }
            try box.write(".claude/projects/\(ConversationStore.projectKey(cwd: folder))/\(id).jsonl",
                (lines + [#"{"type":"user","message":{"role":"user","content":"a \"model\":\"day-b\" in text"}}"#]).joined(separator: "\n") + "\n")
        }
        try transcript(["claude-opus-5-5", "day-a", "<synthetic>"])
        for args in [["--resume", id], ["--resume=\(id)"], ["--continue"], ["-c"]] {
            XCTAssertEqual(models(try plan(box, runner, folder, args)), ["--model=default"], "\(args)")
            XCTAssertTrue(launch(box).contains("+model-reset"))
        }
        // The account's own choice, when it has one.
        try box.write(".claude/settings.json", #"{"model": "sonnet"}"#)
        XCTAssertEqual(models(try plan(box, runner, folder, ["--resume", id])), ["--model=sonnet"])
        // A model given to the launch decides, unless it is the gateway's too (kept by a restart).
        XCTAssertEqual(models(try plan(box, runner, folder, ["--resume", id, "--model", "opus"])), [])
        XCTAssertEqual(models(try plan(box, runner, folder, ["--model", "day-b", "--resume", id])), ["--model=sonnet"])
        XCTAssertEqual(models(try plan(box, runner, folder, ["--resume", id], env: ["ANTHROPIC_MODEL": "opus"])), [])
        // Someone who sends Claude elsewhere themselves may well have that model there.
        XCTAssertEqual(models(try plan(box, runner, folder, ["--resume", id], env: ["ANTHROPIC_BASE_URL": "https://own.example.com"])), [])
        try box.write(".claude/settings.json", #"{"env": {"ANTHROPIC_BASE_URL": "https://own.example.com"}}"#)
        XCTAssertEqual(models(try plan(box, runner, folder, ["--resume", id])), [])
        try box.write(".claude/settings.json", "{}")
        // New chats, and chats last on Claude, are not touched.
        XCTAssertEqual(models(try plan(box, runner, folder, [])), [])
        try transcript(["day-a", "claude-opus-5-5"])
        XCTAssertEqual(models(try plan(box, runner, folder, ["--resume", id])), [])
        // With a setting, that is the model in both directions.
        try transcript(["day-a"])
        try FolderModels(env: box.env).set(folder: folder, to: .claude(.haiku))
        XCTAssertEqual(models(try plan(box, runner, folder, ["--resume", id])), ["--model=haiku"])
        try transcript(["claude-haiku-5-5"])
        try FolderModels(env: box.env).set(folder: folder, to: .tier(.quick))
        let there = try plan(box, runner, folder, ["--resume", id])
        XCTAssertTrue(["--model=day-a", "--model=night-a"].contains(there.extraArgs.last ?? ""))
    }

    // MARK: What is shown

    func testTheReportSaysWhereTheSettingComesFromAndWhatAChatWouldRunOn() throws {
        let (box, _) = try gatewayBox()
        let store = FolderModels(env: box.env)
        let parent = try box.mkdir("code").path, child = try box.mkdir("code/app").path
        let none = store.report(for: child)
        XCTAssertEqual([none.setting, none.setOn, none.model], ["usual", nil, nil])
        XCTAssertEqual(none.summary, "Claude as usual (nothing set)")
        try store.set(folder: parent, to: .claude(.haiku))
        let pinned = store.report(for: child)
        XCTAssertEqual([pinned.setting, pinned.setOn, pinned.model], ["haiku", parent, "haiku"])
        XCTAssertFalse(pinned.gateway)
        XCTAssertEqual(pinned.summary, "Claude Haiku (set on \(parent))")
        try store.set(folder: child, to: .usual)
        XCTAssertEqual(store.report(for: child).summary, "Claude as usual (set here)")

        try store.set(folder: parent, to: .tier(.quick))
        let tier = store.report(for: parent)
        XCTAssertTrue(tier.gateway)
        XCTAssertTrue(["day-a", "night-a"].contains(tier.model ?? ""))
        XCTAssertEqual(tier.fallback, "haiku")
        XCTAssertTrue(tier.summary.contains("through the gateway"), tier.summary)
        try Delegates(env: box.env).pause()
        let paused = store.report(for: parent)
        XCTAssertFalse(paused.gateway)
        XCTAssertEqual(paused.model, "haiku")
        XCTAssertTrue(paused.summary.contains("delegating is paused"), paused.summary)
    }

    func testChoosingATierSaysWhoGetsTheChats() throws {
        let (box, _) = try gatewayBox()
        let choices = FolderModels(env: box.env).choices()
        XCTAssertEqual(choices.map(\.id), ["usual", "haiku", "sonnet", "opus", "tier:quick", "tier:standard", "tier:heavy"])
        XCTAssertEqual(choices.filter { $0.warning != nil }.map(\.id), ["tier:quick", "tier:standard", "tier:heavy"])
        let warning = try XCTUnwrap(choices.first { $0.id == "tier:quick" }?.warning)
        for part in ["the folders below it", "other model providers", "selfhosted", "cloud", "Claude Haiku"] {
            XCTAssertTrue(warning.contains(part), "\(part): \(warning)")
        }
        // Without a model to run on there is no tier to choose.
        let empty = try Sandbox()
        XCTAssertEqual(FolderModels(env: empty.env).choices().map(\.id), ["usual", "haiku", "sonnet", "opus"])
        XCTAssertThrowsError(try FolderModels(env: empty.env).set(folder: try empty.mkdir("p").path, to: .tier(.quick)))
    }

    func testTheStateAndWhereAmIShowIt() async throws {
        let box = try Sandbox()
        let folder = try box.mkdir("code").path, sub = try box.mkdir("code/app").path
        try FolderModels(env: box.env).set(folder: folder, to: .claude(.haiku))
        let state = StateReport.build(env: box.env, sessions: [])
        let row = try XCTUnwrap(state.folders.first { $0.path == folder }, "a folder with only this setting is listed")
        XCTAssertFalse(row.assigned)
        XCTAssertEqual(row.runsOn.setOn, folder)
        XCTAssertNil(state.folderModelsProblem)
        XCTAssertEqual(state.folderModelChoices.first?.id, "usual")

        let server = SpilloverMcpTools(env: box.env, mode: .act, callerFolder: sub, botNames: { [] }).server(version: "t")
        let reply = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"where_am_i","arguments":{}}}"#)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(reply).utf8)) as? [String: Any])
        let content = try XCTUnwrap((object["result"] as? [String: Any])?["content"] as? [[String: Any]])
        let here = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data((content[0]["text"] as? String ?? "").utf8)) as? [String: Any])
        let runsOn = try XCTUnwrap(here["runsOn"] as? [String: Any])
        XCTAssertEqual(runsOn["setting"] as? String, "haiku")
        XCTAssertEqual(runsOn["setOn"] as? String, folder)
        XCTAssertEqual(runsOn["model"] as? String, "haiku")
        XCTAssertFalse(server.toolNames.contains { $0.contains("model") }, "no tool changes it")
    }

    // MARK: The ops bot

    func testTheOpsBotGetsHaikuOnlyWhereNothingIsSetAndClearTakesOnlyThatBack() throws {
        let (box, runner) = try gatewayBox()
        let ops = OpsBot(env: box.env), store = FolderModels(env: box.env)
        let bot = try box.mkdir(".orca/bots/ops-bot").path
        XCTAssertEqual(try ops.set(name: "Ops Bot", key: "k", folder: bot).model, .set)
        XCTAssertEqual(store.choice(for: bot)?.model, .claude(.haiku))
        let p = try plan(box, runner, bot, orcaArgs)
        XCTAssertEqual(models(p), ["--model=haiku"])
        XCTAssertNil(p.environment["ANTHROPIC_BASE_URL"])
        XCTAssertEqual(runner.calls.count, 0)
        XCTAssertEqual(try ops.set(name: "Ops Bot", key: "k", folder: bot).model, .kept(.claude(.haiku)))
        XCTAssertTrue(try ops.clear())
        XCTAssertNil(ops.current())
        XCTAssertNil(store.choice(for: bot))

        // The person's own setting stays through both, also when it is Haiku too.
        for own in [FolderModel.usual, .claude(.haiku), .tier(.quick)] {
            try store.set(folder: bot, to: own)
            XCTAssertEqual(try ops.set(name: "Ops Bot", key: "k", folder: bot).model, .kept(own))
            XCTAssertFalse(try ops.clear())
            XCTAssertEqual(store.choice(for: bot)?.model, own)
        }
        // One they chose after the command is theirs as well.
        try store.reset(folder: bot)
        try ops.set(name: "Ops Bot", key: "k", folder: bot)
        try store.set(folder: bot, to: .claude(.haiku))
        XCTAssertFalse(try ops.clear())
        XCTAssertEqual(store.choice(for: bot)?.model, .claude(.haiku))

        // A tier on a folder above is not enough: the bot's own folder has nothing set.
        try store.reset(folder: bot)
        try store.set(folder: box.home.appendingPathComponent(".orca").path, to: .tier(.quick))
        XCTAssertEqual(try ops.set(name: "Ops Bot", key: "k", folder: bot).model, .set)
        XCTAssertEqual(store.choice(for: bot)?.model, .claude(.haiku))
        // Another ops bot: the first one's folder goes back to what it was.
        let second = try box.mkdir(".orca/bots/second").path
        try ops.set(name: "Second", key: "k2", folder: second)
        XCTAssertEqual(store.choice(for: bot)?.folder, box.home.appendingPathComponent(".orca").path)
        XCTAssertEqual(store.choice(for: second)?.model, .claude(.haiku))
    }

    func testAnOpsBotSetBeforeThisMovesToHaikuOnceAndNeverToATier() throws {
        for (tier, person) in [("\"tier\": \"heavy\",", nil), ("", nil), ("\"tier\": \"quick\",", FolderModel.usual)] as [(String, FolderModel?)] {
            let (box, runner) = try gatewayBox()
            let ops = OpsBot(env: box.env), store = FolderModels(env: box.env)
            let bot = try box.mkdir(".orca/bots/ops-bot").path
            if let person { try store.set(folder: bot, to: person) }
            try box.write(".spillover/mcp-server.json",
                #"{"opsBot": {"name": "Ops Bot", "key": "k", "setAt": "2026-12-15T10:00:00Z", \#(tier) "folder": "\#(bot)"}}"#, mode: 0o600)
            XCTAssertEqual(try ops.migrate(), person == nil)
            XCTAssertEqual(store.choice(for: bot)?.model, person ?? .claude(.haiku))
            XCTAssertEqual(ops.current()?.name, "Ops Bot")
            XCTAssertFalse(box.read(ops.file).contains("tier"))
            XCTAssertNil(try plan(box, runner, bot, orcaArgs).environment["ANTHROPIC_BASE_URL"])
            // Whatever the person does afterwards is not undone.
            try store.reset(folder: bot)
            XCTAssertFalse(try ops.migrate())
            XCTAssertNil(store.choice(for: bot))
        }
        let none = try Sandbox()
        XCTAssertFalse(try OpsBot(env: none.env).migrate())
        XCTAssertFalse(FileManager.default.fileExists(atPath: OpsBot(env: none.env).file.path))
    }

    func testAnUpdateMovesTheOpsBotAndABrokenFileIsTriedAgain() throws {
        let box = try Sandbox()
        let bot = try box.mkdir(".orca/bots/ops-bot").path
        try box.write(".spillover/mcp-server.json",
            #"{"opsBot": {"name": "Ops Bot", "key": "k", "setAt": "2026-12-15T10:00:00Z", "folder": "\#(bot)"}}"#, mode: 0o600)
        try box.write(fileName, "broken", mode: 0o600)
        XCTAssertEqual(Setup(env: box.env).updateOpsBot().map(\.ok), [false])
        try FileManager.default.removeItem(at: FolderModels(env: box.env).file)
        XCTAssertEqual(Setup(env: box.env).updateOpsBot().map(\.ok), [true])
        XCTAssertEqual(FolderModels(env: box.env).choice(for: bot)?.model, .claude(.haiku))
        XCTAssertEqual(Setup(env: box.env).updateOpsBot().count, 0)
    }
}
