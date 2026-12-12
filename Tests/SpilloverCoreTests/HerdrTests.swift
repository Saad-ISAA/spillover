import Foundation
import XCTest

@testable import SpilloverCore

/// Chats in Herdr terminals. Every test runs a fake `hc` on PATH that records its calls; no
/// Herdr core is ever reached.
final class HerdrTests: XCTestCase {
    /// A sandbox with a fake `hc` that writes each call as one line (arguments separated by
    /// U+001F, then the socket it was given and whether it was told a terminal id), and fails
    /// `send` to the terminal named in `HC_FAIL_TERMINAL`, as hc does for a finished terminal,
    /// refuses `send` to `HC_BLOCKED_TERMINAL` as hc does for a program waiting on a question, and
    /// answers `get` with the status in `HC_STATUS` (`state` or `state:kind`), if any, or with the
    /// whole terminal in `HC_GET_JSON`.
    /// Kept for the whole test: a sandbox deletes its home when it goes away.
    private var boxes: [Sandbox] = []

    private func sandbox(herdrOn: Bool = true, launcher: Bool = true) throws -> (Sandbox, SBEnvironment, URL) {
        let box = try Sandbox()
        boxes.append(box)
        let log = box.root.appendingPathComponent("hc.log")
        try box.write("tools/hc", """
            #!/bin/sh
            if [ "$1" = send ] && [ "$2" = "$HC_FAIL_TERMINAL" ]; then echo "terminal t9 has finished" >&2; exit 3; fi
            if [ "$1" = send ] && [ "$2" = "$HC_BLOCKED_TERMINAL" ]; then
              printf '%s\n' '{"error":{"kind":"blocked","message":"blocked"}}' >&2; exit 3; fi
            if [ "$1" = get ] && [ -n "$HC_GET_JSON" ]; then printf '%s\n' "$HC_GET_JSON"; fi
            if [ "$1" = get ] && [ -n "$HC_STATUS" ]; then
              state="${HC_STATUS%%:*}"; kind=""; case "$HC_STATUS" in *:*) kind="${HC_STATUS#*:}";; esac
              printf '{"address":"%s","status":{"state":"%s","kind":"%s"}}\n' "$3" "$state" "$kind"; fi
            { for a in "$@"; do printf '%s\\037' "$a"; done; printf 'socket=%s id=%s\\n' "${HC_TERMINAL_SOCKET:-}" "${HC_TERMINAL_ID:+set}"; } >> "$HC_LOG"
            """, mode: 0o755)
        var env = box.env
        env.processEnv = [
            "PATH": box.home.appendingPathComponent("tools").path + ":/usr/bin:/bin", "HC_LOG": log.path,
            "HC_FAIL_TERMINAL": "t9", "HC_TERMINAL_ID": "t-of-the-app",
        ]
        if launcher { try box.fakeExecutable(".spillover/shims/claude") }
        var policy = AutoPolicyStore(env: env).current()
        policy.herdr = herdrOn
        policy.resumeChats = true
        try AutoPolicyStore(env: env).save(policy)
        return (box, env, log)
    }

    /// Each recorded call: its arguments, and the socket/id it ran with. Status reads
    /// (`get --json`, which change nothing) are left out unless asked for.
    private func calls(_ log: URL, includingStatus: Bool = false) -> [(args: [String], tail: String)] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map { line in
            var parts = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            let tail = parts.removeLast()
            return (parts, tail)
        }.filter { includingStatus || $0.args.first != "get" }
    }

    private func session(
        _ pid: Int32, id: String?, configDir: String? = nil, terminal: String? = "t1", cwd: String = "/Users/example/app"
    ) -> RunningSession {
        RunningSession(
            pid: pid, executable: "/usr/local/bin/claude", cwd: cwd, configDir: configDir, spilloverProfile: nil,
            startedAt: Date(), conversationId: id, herdr: terminal.map { HerdrTerminal(id: $0, socket: "/run/hc.sock") })
    }

    private let chatID = "0f3c2a1b-1111-4222-8333-944455556666"

    private func stop(_ profileId: String) -> LimitStop {
        LimitStop(
            conversationId: chatID, cwd: "/Users/example/app", title: "Fix the parser", stoppedAt: Date(),
            profileId: profileId, transcript: URL(fileURLWithPath: "/dev/null"))
    }

    // MARK: Finding chats in Herdr terminals

    func testTheScannerKeepsOnlyTheTerminalVariables() {
        let environ = Array("HC_TERMINAL_ID=t4\0HC_TERMINAL_SOCKET=/run/hc.sock\0API_KEY=secret\0HOME=/x\0".utf8)
        let parsed = SessionScanner.parseProcFiles(cmdline: Array("claude\0".utf8), environ: environ)
        XCTAssertEqual(parsed.env, ["HC_TERMINAL_ID": "t4", "HC_TERMINAL_SOCKET": "/run/hc.sock"])
        XCTAssertEqual(Herdr.terminal(in: parsed.env), HerdrTerminal(id: "t4", socket: "/run/hc.sock"))
        XCTAssertNil(Herdr.terminal(in: ["HC_TERMINAL_ID": ""]))
        XCTAssertEqual(Herdr.terminal(in: ["HC_TERMINAL_ID": "t2"]), HerdrTerminal(id: "t2", socket: nil))
    }

    func testAChatStartedWithASessionIdIsKnownByIt() {
        XCTAssertEqual(ConversationID.of(args: ["--session-id=\(chatID)"]), chatID)
        XCTAssertEqual(ConversationID.of(args: ["--session-id", chatID]), chatID)
        XCTAssertEqual(ConversationID.of(args: ["--resume", chatID]), chatID)
        XCTAssertNil(ConversationID.of(args: ["--model", "opus"]))
        XCTAssertNil(ConversationID.from(args: ["--session-id", chatID]), "the launcher only hands off resumed chats")
    }

    func testTheLauncherNamesNewChatsInHerdrTerminalsOnlyWithHerdrOn() throws {
        let (box, env, _) = try sandbox()
        let claude = try box.fakeExecutable("bin/claude")
        var base = env.processEnv
        base["SPILLOVER_REAL_CLAUDE"] = claude.path
        func extras(_ args: [String], mode: LaunchMode = .shellShim, environment: [String: String]? = nil) -> [String] {
            let request = LaunchRequest(mode: mode, cwd: box.home.path, args: args, environment: environment ?? base)
            guard case .exec(let plan, _) = LaunchPlanner(env: env).plan(request) else { return ["refused"] }
            return plan.extraArgs
        }
        let named = extras([])
        XCTAssertEqual(named.count, 1)
        XCTAssertNotNil(ConversationID.of(args: named), "a valid id: \(named)")
        XCTAssertEqual(extras(["--dangerously-skip-permissions"]).count, 1)
        // An option's value is not a prompt.
        XCTAssertEqual(extras(["--permission-mode", "bypassPermissions"]).count, 1)
        XCTAssertEqual(extras(["--model", "opus", "--permission-mode=plan"]).count, 1)
        XCTAssertEqual(extras(["--add-dir", "/Users/example/a", "/Users/example/b", "--effort", "high"]).count, 1)
        XCTAssertEqual(extras(["--worktree", "--model", "opus"]).count, 1)
        XCTAssertEqual(extras(["--model", "opus", "fix the tests"]), [], "a prompt after an option's value is still a prompt")
        XCTAssertEqual(extras(["--model", "opus", "--resume", chatID]), [])
        XCTAssertEqual(extras(["--cloud", "a task"]), [], "a cloud session is not a chat here")
        XCTAssertEqual(extras(["--resume", chatID]), [])
        XCTAssertEqual(extras(["-c"]), [])
        XCTAssertEqual(extras(["-p", "hello"]), [])
        XCTAssertEqual(extras(["mcp", "list"]), [])
        XCTAssertEqual(extras(["fix the tests"]), [], "a prompt as the first word is left alone")
        XCTAssertEqual(extras(["--version"]), [])
        XCTAssertEqual(extras([], environment: base.filter { $0.key != "HC_TERMINAL_ID" }), [], "not in a Herdr terminal")
        var off = AutoPolicyStore(env: env).current()
        off.herdr = false
        try AutoPolicyStore(env: env).save(off)
        XCTAssertEqual(extras([]), [], "Herdr turned off")
    }

    func testHcIsFoundOnThePathAndOnlyUsedWhenTurnedOn() throws {
        let (box, env, _) = try sandbox(herdrOn: false)
        let herdr = Herdr(env: env)
        XCTAssertEqual(herdr.executable(), box.home.appendingPathComponent("tools/hc").path)
        XCTAssertFalse(herdr.isOn)
        var bare = env
        bare.processEnv = ["PATH": "/nonexistent"]
        XCTAssertNil(Herdr(env: bare).executable())
        XCTAssertFalse(StateReport.build(env: bare, now: Date(), sessions: []).setup.herdr.found)
        let state = StateReport.build(env: env, now: Date(), sessions: [])
        XCTAssertTrue(state.setup.herdr.found)
        XCTAssertFalse(state.setup.herdr.on)
    }

    func testThePolicyCommandTurnsHerdrOnAndOff() throws {
        let (_, env, _) = try sandbox(herdrOn: false)
        let commands = FrontEndCommands(service: AppService(env: env))
        XCTAssertTrue(try commands.policy(["herdr", "on"]).herdr)
        XCTAssertTrue(Herdr(env: env).isOn)
        XCTAssertFalse(try commands.policy(["herdr", "off"]).herdr)
        XCTAssertThrowsError(try commands.policy(["herdr", "maybe"]))
    }

    func testOnlyPlainPathsAreTypedIntoAShell() {
        let shim = "/Users/example/.spillover/shims/claude"
        XCTAssertEqual(
            Herdr.restartLine(claude: shim, cwd: "/Users/example/my app $HOME `x`", conversationId: chatID),
            "cd -- '/Users/example/my app $HOME `x`' && '\(shim)' --resume \(chatID)", "single quotes keep $ and backticks as text")
        for odd in ["/Users/example/it's", "/Users/example/a\\b", "/Users/example/a\nrm -rf x", "/Users/example/a\u{1B}[0m", "/Users/example/a\u{2028}b", ""] {
            XCTAssertNil(Herdr.restartLine(claude: shim, cwd: odd, conversationId: chatID), odd)
        }
        XCTAssertNil(Herdr.restartLine(claude: shim, cwd: "/Users/example/app", conversationId: "x; rm"))
    }

    func testAnOddFolderIsPassedAsAnArgumentNeverTyped() throws {
        let (_, env, log) = try sandbox()
        // A quote and a backslash (a newline is refused the same way; see the test above).
        let odd = "/Users/example/it's a \\ folder"
        let outcome = try Herdr(env: env).restart(conversationId: chatID, cwd: odd, in: HerdrTerminal(id: "t1", socket: nil))
        XCTAssertEqual(outcome, .newTerminal)
        let shim = env.paths.shimsDir.appendingPathComponent("claude").path
        XCTAssertEqual(calls(log).map(\.args), [["run", "--bg", "--no-parent", "--cwd", odd, "--", shim, "--resume", chatID]])
    }

    // MARK: A new terminal in place of an ended one

    private let endedJSON = """
        {"address":"t9","state":"finished","name":"app-docs","keep":true,
         "labels":{"herdr.space":"app","herdr.tab":"docs","where":"App / 1 · Docs"},
         "argv":["/usr/local/bin/claude","--permission-mode","bypassPermissions","--model=opus","--verbose","--resume","x"]}
        """

    func testAnEndedTerminalIsReadForWhatTheNewOneKeeps() {
        let ended = Herdr.parseEnded(endedJSON)
        XCTAssertEqual(ended, Herdr.EndedTerminal(
            name: "app-docs", labels: ["herdr.space": "app", "herdr.tab": "docs"], keep: true,
            claudeOptions: ["--permission-mode", "bypassPermissions", "--model", "opus"]))
        // A live terminal is never replaced; nothing usable is nil.
        XCTAssertNil(Herdr.parseEnded(endedJSON.replacingOccurrences(of: "finished", with: "live")))
        XCTAssertNil(Herdr.parseEnded("not json"))
        // A name hc would refuse is dropped, the rest kept.
        let odd = Herdr.parseEnded(#"{"state":"finished","name":"Bad Name!","labels":{"k":"v\nx","ok":"1"}}"#)
        XCTAssertEqual(odd, Herdr.EndedTerminal(name: nil, labels: ["ok": "1"], keep: false, claudeOptions: []))
    }

    func testOnlyKeptClaudeOptionsWithPlainValuesCarryOver() {
        XCTAssertEqual(Herdr.claudeOptions(in: ["claude", "--dangerously-skip-permissions", "--resume", "x"]), ["--dangerously-skip-permissions"])
        XCTAssertEqual(Herdr.claudeOptions(in: ["claude", "--permission-mode=plan"]), ["--permission-mode", "plan"])
        // A value that looks like another option, or holds anything odd, is not taken.
        XCTAssertEqual(Herdr.claudeOptions(in: ["claude", "--permission-mode", "--resume", "x"]), [])
        XCTAssertEqual(Herdr.claudeOptions(in: ["claude", "--model", "a b;c", "--mcp-config=/tmp/x.json"]), [])
        XCTAssertEqual(Herdr.claudeOptions(in: ["claude", "--model"]), [])
        XCTAssertEqual(Herdr.claudeOptions(in: ["claude", "--dangerously-skip-permissions=yes"]), [])
    }

    func testANewTerminalTakesTheEndedOnesPlace() throws {
        var (_, env, log) = try sandbox()
        env.processEnv["HC_GET_JSON"] = endedJSON.replacingOccurrences(of: "\n", with: " ")
        let outcome = try Herdr(env: env).restart(conversationId: chatID, cwd: "/Users/example/app", in: HerdrTerminal(id: "t9", socket: nil))
        XCTAssertEqual(outcome, .newTerminal)
        let shim = env.paths.shimsDir.appendingPathComponent("claude").path
        let made = calls(log).map(\.args)
        // (The refused restart line is not logged: hc fails it for the ended terminal first.)
        XCTAssertEqual(made.count, 2)
        guard made.count == 2 else { return }
        // The new terminal starts before the ended one goes, so its space is never left empty
        // (a Herdr window drops an empty space and the name the person gave it).
        XCTAssertEqual(made[1], ["rm", "t9"])
        XCTAssertEqual(made[0], [
            "run", "--bg", "--no-parent", "--cwd", "/Users/example/app", "--name", "app-docs",
            "--label", "herdr.space=app", "--label", "herdr.tab=docs", "--keep",
            "--", shim, "--permission-mode", "bypassPermissions", "--model", "opus", "--resume", chatID,
        ])
    }

    func testWithoutAnEndedTerminalTheNewOneStartsPlain() throws {
        var (_, env, log) = try sandbox()
        env.processEnv["HC_GET_JSON"] = endedJSON.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "finished", with: "live")
        _ = try Herdr(env: env).restart(conversationId: chatID, cwd: "/Users/example/app", in: HerdrTerminal(id: "t9", socket: nil))
        let shim = env.paths.shimsDir.appendingPathComponent("claude").path
        let made = calls(log).map(\.args)
        XCTAssertFalse(made.contains { $0.first == "rm" }, "a live terminal is never removed")
        XCTAssertEqual(made.last, ["run", "--bg", "--no-parent", "--cwd", "/Users/example/app", "--", shim, "--resume", chatID])
    }

    // MARK: Moving a chat

    func testMovesTreatAHerdrChatLikeAPanelChat() throws {
        let (_, env, _) = try sandbox()
        let work = Profile(id: "work", displayName: "Work", configDir: "/Users/example/.spillover/profiles/work")
        let profiles = [Profile.builtInDefault(), work]
        let a = SessionAssessment(session: session(10, id: chatID), actualProfileId: Profile.defaultID, state: .stale(expected: "work"))
        func check(_ s: SessionAssessment, herdr: Bool) -> ChatMover.Check {
            ChatMover.check(
                s, automatic: false, profiles: profiles, demo: false, inProgress: false,
                editorConnected: { _ in false }, loggedOut: { _ in false }, herdr: herdr)
        }
        guard case .start(let request) = check(a, herdr: true) else { return XCTFail() }
        XCTAssertEqual(request.target, work)
        guard case .info = check(a, herdr: false) else { return XCTFail("without Herdr a terminal chat keeps its account") }
        let unnamed = SessionAssessment(session: session(11, id: nil), actualProfileId: Profile.defaultID, state: .stale(expected: "work"))
        guard case .info(let why) = check(unnamed, herdr: true) else { return XCTFail() }
        XCTAssertTrue(why.contains("before Herdr was turned on"))
        _ = env
    }

    func testAMovedChatStartsAgainInItsTerminalAndIsToldToResume() async throws {
        let (_, env, log) = try sandbox()
        let work = try ProfileStore(env: env).create(displayName: "Work")
        let restarted = session(20, id: chatID, configDir: work.configDir, terminal: "t1")
        let chats = HerdrChats(env: env, sessions: { [restarted] }, attempts: 1, interval: 0, settle: 0)
        let request = MoveRequest(session: session(10, id: chatID), conversationId: chatID, cwd: "/Users/example/app",
                                  source: .builtInDefault(), target: work)

        let phase = await chats.continueMoved(request, resumeWork: true)
        XCTAssertEqual(phase, .resumed)
        let made = calls(log)
        XCTAssertEqual(made.count, 2)
        XCTAssertEqual(made[0].args, ["send", "t1", Herdr.restartLine(claude: env.paths.shimsDir.appendingPathComponent("claude").path, cwd: "/Users/example/app", conversationId: chatID)!])
        XCTAssertEqual(made[1].args, ["send", "t1", ChatMover.movedMessage])
        XCTAssertEqual(made[0].tail, "socket=/run/hc.sock id=", "the chat's core, called from outside its terminal")

        let quiet = await chats.continueMoved(request, resumeWork: false)
        XCTAssertEqual(quiet, .done)
    }

    func testAChatWhoseTerminalEndedStartsInANewOne() async throws {
        let (_, env, log) = try sandbox()
        let work = try ProfileStore(env: env).create(displayName: "Work")
        let restarted = session(20, id: chatID, configDir: work.configDir, terminal: "t12")
        let chats = HerdrChats(env: env, sessions: { [restarted] }, attempts: 1, interval: 0, settle: 0)
        let request = MoveRequest(session: session(10, id: chatID, terminal: "t9"), conversationId: chatID,
                                  cwd: "/Users/example/app", source: .builtInDefault(), target: work)

        let phase = await chats.continueMoved(request, resumeWork: true)
        XCTAssertEqual(phase, .resumed)
        let shim = env.paths.shimsDir.appendingPathComponent("claude").path
        XCTAssertEqual(calls(log).map(\.args), [
            ["run", "--bg", "--no-parent", "--cwd", "/Users/example/app", "--", shim, "--resume", chatID],
            ["send", "t12", ChatMover.movedMessage],
        ])
    }

    func testAMoveFailsPlainlyWithoutTheLauncherOrWhenTheChatDoesNotComeBack() async throws {
        let (_, env, log) = try sandbox(launcher: false)
        let work = try ProfileStore(env: env).create(displayName: "Work")
        let request = MoveRequest(session: session(10, id: chatID), conversationId: chatID, cwd: "/Users/example/app",
                                  source: .builtInDefault(), target: work)
        let none = HerdrChats(env: env, sessions: { [] }, attempts: 1, interval: 0, settle: 0)
        let missing = await none.continueMoved(request, resumeWork: true)
        XCTAssertEqual(missing, .failed(Herdr.Failure.launcherMissing.localizedDescription))
        XCTAssertTrue(calls(log).isEmpty)

        try Sandbox.addLauncher(env)
        guard case .failed(let why) = await none.continueMoved(request, resumeWork: true) else { return XCTFail() }
        XCTAssertTrue(why.contains("did not start again"))
        XCTAssertEqual(calls(log).count, 1, "nothing typed into a chat that is not there")
    }

    // MARK: Resuming after a limit

    func testAChatOnItsOwnAccountIsToldToResume() async throws {
        let (_, env, log) = try sandbox()
        let waiting = session(10, id: chatID)
        let ended = EndRecorder()
        let chats = HerdrChats(env: env, sessions: { [waiting] }, end: { ended.record($0) }, attempts: 1, interval: 0, settle: 0)
        let outcome = await chats.resume(stop(Profile.defaultID), target: .builtInDefault(), profiles: [.builtInDefault()])
        XCTAssertEqual(outcome, .resumed)
        XCTAssertEqual(calls(log).map(\.args), [["send", "t1", LimitStops.message]])
        XCTAssertEqual(ended.pids, [])
    }

    func testAChatOnTheFullAccountIsRestartedOnTheNextOneThenResumed() async throws {
        let (_, env, log) = try sandbox()
        let work = try ProfileStore(env: env).create(displayName: "Work")
        let profiles = [Profile.builtInDefault(), work]
        let ended = EndRecorder()
        let old = session(10, id: chatID)
        let new = session(30, id: chatID, configDir: work.configDir, terminal: "t1")
        let chats = HerdrChats(
            env: env, sessions: { ended.pids.isEmpty ? [old] : [new] }, end: { ended.record($0) },
            attempts: 1, interval: 0, settle: 0)

        let outcome = await chats.resume(stop(Profile.defaultID), target: work, profiles: profiles)
        XCTAssertEqual(outcome, .resumed)
        XCTAssertEqual(ended.pids, [10])
        let shim = env.paths.shimsDir.appendingPathComponent("claude").path
        XCTAssertEqual(calls(log).map(\.args), [
            ["send", "t1", Herdr.restartLine(claude: shim, cwd: "/Users/example/app", conversationId: chatID)!],
            ["send", "t1", LimitStops.message],
        ])
    }

    // MARK: Chats waiting on one of Claude's questions

    func testHcStatusAndRefusalsAreReadFromItsJSONOnly() {
        XCTAssertEqual(
            Herdr.parseStatus(#"{"address":"t1","screen":"secret text","status":{"state":"blocked","kind":"question","msg":"x"}}"#),
            Herdr.Status(state: "blocked", kind: "question"))
        XCTAssertEqual(Herdr.parseStatus(#"{"status":{"state":"idle"}}"#), Herdr.Status(state: "idle", kind: nil))
        XCTAssertNil(Herdr.parseStatus(#"{"status":null}"#))
        XCTAssertNil(Herdr.parseStatus("not json"))
        XCTAssertEqual(Herdr.errorKind(#"{"error":{"kind":"blocked","message":"blocked"}}"#), "blocked")
        XCTAssertNil(Herdr.errorKind("terminal t9 has finished"))
    }

    func testAMovedChatWaitingOnAQuestionIsNotTypedIntoAndNeedsThePerson() async throws {
        var (_, env, log) = try sandbox()
        env.processEnv["HC_STATUS"] = "blocked:question"
        let work = try ProfileStore(env: env).create(displayName: "Work")
        try Data(#"{"hasCompletedOnboarding":true}"#.utf8).write(to: ClaudeAccountState(env: env).stateFile(for: work))
        let restarted = session(20, id: chatID, configDir: work.configDir, terminal: "t1")
        let chats = HerdrChats(env: env, sessions: { [restarted] }, attempts: 1, interval: 0, settle: 0)
        let request = MoveRequest(session: session(10, id: chatID), conversationId: chatID, cwd: "/Users/example/app",
                                  source: .builtInDefault(), target: work)

        let phase = await chats.continueMoved(request, resumeWork: true)
        guard case .needsYou(let what, let resumesWork) = phase else { return XCTFail("\(phase)") }
        XCTAssertTrue(resumesWork)
        XCTAssertTrue(what.contains("Herdr terminal t1"), what)
        XCTAssertTrue(what.contains("trusting the folder"), what)
        XCTAssertEqual(calls(log).map(\.args.first), ["send"], "only the restart line; nothing typed into the question")
        XCTAssertEqual(calls(log, includingStatus: true).last?.args, ["get", "--json", "t1"])

        guard case .needsYou(_, false) = await chats.continueMoved(request, resumeWork: false) else {
            return XCTFail("a move without work to resume is not reported done while Claude waits")
        }
        let text = ChatMover.outcomeMessage(phase, target: work, folder: "/Users/example/app")
        XCTAssertEqual(text?.notice, .info)
        XCTAssertTrue(text?.text.contains("Open the chat and answer Claude's question") ?? false)
        XCTAssertTrue(text?.text.contains("Continue") ?? false)
    }

    func testAnAccountThatNeverRanClaudeIsNamedAsShowingItsFirstRunScreens() async throws {
        var (_, env, _) = try sandbox()
        env.processEnv["HC_STATUS"] = "blocked"
        let team = try ProfileStore(env: env).create(displayName: "Team")
        let restarted = session(20, id: chatID, configDir: team.configDir, terminal: "t1")
        let chats = HerdrChats(env: env, sessions: { [restarted] }, attempts: 1, interval: 0, settle: 0)
        let request = MoveRequest(session: session(10, id: chatID), conversationId: chatID, cwd: "/Users/example/app",
                                  source: .builtInDefault(), target: team)
        guard case .needsYou(let what, _) = await chats.continueMoved(request, resumeWork: false) else { return XCTFail() }
        XCTAssertTrue(what.contains("first-run screens for Team"), what)
    }

    func testARefusedResumeMessageMeansTheChatNeedsThePerson() async throws {
        var (_, env, log) = try sandbox()
        env.processEnv["HC_BLOCKED_TERMINAL"] = "t1"
        env.processEnv["HC_STATUS"] = "idle"
        let waiting = session(10, id: chatID)
        let chats = HerdrChats(env: env, sessions: { [waiting] }, attempts: 1, interval: 0, settle: 0)
        guard case .needsYou(let what) = await chats.resume(stop(Profile.defaultID), target: .builtInDefault(), profiles: [.builtInDefault()])
        else { return XCTFail() }
        XCTAssertTrue(what.contains("t1"))

        // A restart line refused by a waiting program is not retried in a new terminal.
        let work = try ProfileStore(env: env).create(displayName: "Work")
        let request = MoveRequest(session: session(10, id: chatID), conversationId: chatID, cwd: "/Users/example/app",
                                  source: .builtInDefault(), target: work)
        guard case .needsYou = await chats.continueMoved(request, resumeWork: true) else { return XCTFail() }
        XCTAssertFalse(calls(log).contains { $0.args.first == "run" })
    }

    func testContinueTypesOnlyOnceClaudeNoLongerWaits() async throws {
        var (_, env, log) = try sandbox()
        env.processEnv["HC_BLOCKED_TERMINAL"] = "t1"
        let waiting = session(10, id: chatID)
        let chats = HerdrChats(env: env, sessions: { [waiting] }, attempts: 1, interval: 0, settle: 0)
        let front = FrontEndCommands(service: AppService(env: env))
        let still = try await front.continueInHerdr([chatID, "--moved"], herdrChats: chats)
        XCTAssertEqual(still.outcome, "needsYou")
        XCTAssertTrue(calls(log).isEmpty)

        env.processEnv["HC_BLOCKED_TERMINAL"] = ""
        let answered = HerdrChats(env: env, sessions: { [waiting] }, attempts: 1, interval: 0, settle: 0)
        let done = try await FrontEndCommands(service: AppService(env: env)).continueInHerdr([chatID, "--moved"], herdrChats: answered)
        XCTAssertEqual(done.outcome, "resumed")
        XCTAssertEqual(calls(log).map(\.args), [["send", "t1", ChatMover.movedMessage]])

        let gone = HerdrChats(env: env, sessions: { [] }, attempts: 1, interval: 0, settle: 0)
        let notThere = try await FrontEndCommands(service: AppService(env: env)).continueInHerdr([chatID], herdrChats: gone)
        XCTAssertEqual(notThere.outcome, "notReachable")
        do {
            _ = try await FrontEndCommands(service: AppService(env: env)).continueInHerdr(["../x"], herdrChats: gone)
            XCTFail("not a conversation id")
        } catch {}
    }

    func testChatsOutsideHerdrAreLeftToTheOtherWays() async throws {
        let (_, env, log) = try sandbox()
        let panel = RunningSession(
            pid: 10, executable: "/Users/example/.vscode/extensions/x/claude", cwd: "/Users/example/app", configDir: nil,
            spilloverProfile: nil, startedAt: Date(), conversationId: chatID, herdr: nil)
        let chats = HerdrChats(env: env, sessions: { [panel, self.session(11, id: nil)] }, attempts: 1, interval: 0, settle: 0)
        let outcome = await chats.resume(stop(Profile.defaultID), target: .builtInDefault(), profiles: [.builtInDefault()])
        XCTAssertEqual(outcome, .notReachable)
        XCTAssertTrue(calls(log).isEmpty)
    }

    func testResumingIsOffUnlessBothSettingsAreOn() async throws {
        let (_, env, log) = try sandbox(herdrOn: false)
        let commands = FrontEndCommands(service: AppService(env: env))
        let report = try await commands.resumeInHerdr([chatID])
        XCTAssertEqual(report.outcome, "off")
        XCTAssertTrue(calls(log).isEmpty)
        await XCTAssertThrowsErrorAsync(try await commands.resumeInHerdr(["../x"]))
    }
}

/// Records which chats were ended.
final class EndRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _pids: [Int32] = []
    var pids: [Int32] { lock.lock(); defer { lock.unlock() }; return _pids }
    func record(_ s: RunningSession) -> Bool {
        lock.lock(); _pids.append(s.pid); lock.unlock()
        return true
    }
}

extension Sandbox {
    static func addLauncher(_ env: SBEnvironment) throws {
        let shim = env.paths.shimsDir.appendingPathComponent("claude")
        try FileManager.default.createDirectory(at: env.paths.shimsDir, withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: shim)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: shim.path)
    }
}

func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("no error thrown", file: file, line: line)
    } catch {}
}
