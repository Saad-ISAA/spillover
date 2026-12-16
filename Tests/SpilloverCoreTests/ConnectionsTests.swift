import Foundation
import XCTest

@testable import SpilloverCore

/// Setup's Connections: finding and choosing what Herdr and Orca need, the read-only check and
/// listing, and moving a Herdr chat into Orca. Every test runs fake `hc` and `orca-ide` scripts in
/// a home of its own; no Herdr core, Orca or real chat is ever reached.
final class ConnectionsTests: XCTestCase {
    static let conversation = "11111111-2222-4333-8444-555555555555"
    private var boxes: [Sandbox] = []

    /// Fake `hc`: logs each call (arguments separated by U+001F) to `HC_LOG`; `server status`
    /// answers unless `HC_DOWN`; `ls` prints `HC_LS`; the n-th `get <t>` prints `$HC_DIR/<t>.<n>.json`
    /// when there is one, else `$HC_DIR/<t>.json`; `rm` fails while `HC_RM_FAIL` is set, and with
    /// `HC_VANISH` the terminal is gone (rm and get fail); `send` fails while `HC_SEND_FAIL` is set.
    static let fakeHc = """
        #!/bin/sh
        { for a in "$@"; do printf '%s\\037' "$a"; done; printf '\\n'; } >> "$HC_LOG"
        echo "hc $1 $2" >> "$STEP_LOG"
        case "$1" in
          server) if [ -n "$HC_DOWN" ]; then echo "herdr-core is not running" >&2; exit 2; fi
                  echo '{"version":"0.1.23","live":2}' ;;
          ls) cat "$HC_LS" ;;
          get) n=$(cat "$HC_DIR/$3.count" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$HC_DIR/$3.count"
               f="$HC_DIR/$3.$n.json"; [ -f "$f" ] || f="$HC_DIR/$3.json"
               cat "$f" 2>/dev/null || { echo "no terminal $3" >&2; exit 3; } ;;
          rm) if [ -n "$HC_VANISH" ]; then rm -f "$HC_DIR/$2.json"; echo "no terminal $2" >&2; exit 3; fi
              if [ -n "$HC_RM_FAIL" ]; then echo "cannot remove $2: it is running" >&2; exit 3; fi ;;
          send) if [ -n "$HC_SEND_FAIL" ]; then echo "terminal $2 has finished" >&2; exit 3; fi ;;
        esac
        exit 0
        """

    /// Fake `orca-ide`: logs each call to `ORCA_LOG`; `status` answers unless `ORCA_DOWN`;
    /// listings print `$ORCA_DIR/<what>.json`; `terminal create` fails while `ORCA_CREATE_FAIL`
    /// is set; `terminal read` prints the next of `$ORCA_DIR/screen-<n>.json`, staying on the last.
    static let fakeOrca = """
        #!/bin/sh
        { for a in "$@"; do printf '%s\\037' "$a"; done; printf '\\n'; } >> "$ORCA_LOG"
        echo "orca $1 $2" >> "$STEP_LOG"
        case "$1 $2" in
          "status --json") if [ -n "$ORCA_DOWN" ]; then echo '{"result":{"runtime":{"reachable":false}}}'; exit 0; fi
                  echo '{"result":{"runtime":{"reachable":true,"appVersion":"1.4.0"}}}' ;;
          "worktree list") cat "$ORCA_DIR/worktrees.json" ;;
          "repo list") cat "$ORCA_DIR/repos.json" ;;
          "agent list") cat "$ORCA_DIR/agents.json" ;;
          "bot list") cat "$ORCA_DIR/bots.json" ;;
          "terminal create") if [ -n "$ORCA_CREATE_FAIL" ]; then echo "no such worktree" >&2; exit 1; fi
                  echo '{"result":{"terminal":{"handle":"term-7"}}}' ;;
          "terminal read") n=$(cat "$ORCA_DIR/count" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$ORCA_DIR/count"
                  f="$ORCA_DIR/screen-$n.json"; [ -f "$f" ] || f=$(ls "$ORCA_DIR"/screen-*.json | sort -V | tail -1); cat "$f" ;;
        esac
        exit 0
        """

    struct World {
        let box: Sandbox
        var env: SBEnvironment
        let hcLog: URL
        let orcaLog: URL
        let orcaDir: URL
        let herdrDir: URL
        let folder: String

        func calls(_ log: URL) -> [[String]] {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map {
                $0.split(separator: "\u{1F}", omittingEmptySubsequences: true).map(String.init)
            }
        }
        var hcCalls: [[String]] { calls(hcLog) }
        var orcaCalls: [[String]] { calls(orcaLog) }

        func write(_ dir: URL, _ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: dir.appendingPathComponent(name))
        }

        func screens(_ list: [[String]]) throws {
            for (i, lines) in list.enumerated() {
                let json = String(decoding: try JSONSerialization.data(withJSONObject: ["result": ["terminal": ["tail": lines]]]), as: UTF8.self)
                try write(orcaDir, "screen-\(i + 1).json", json)
            }
        }
    }

    private func world(extra: [String: String] = [:]) throws -> World {
        let box = try Sandbox()
        boxes.append(box)
        try box.write("tools/hc", Self.fakeHc, mode: 0o755)
        try box.write("tools/orca-ide", Self.fakeOrca, mode: 0o755)
        try box.fakeExecutable(".spillover/shims/claude")
        let folder = try box.mkdir("src/app").path
        let orcaDir = try box.mkdir("fake-orca")
        let herdrDir = try box.mkdir("fake-herdr")
        let w = World(
            box: box, env: box.env, hcLog: box.root.appendingPathComponent("hc.log"),
            orcaLog: box.root.appendingPathComponent("orca.log"), orcaDir: orcaDir, herdrDir: herdrDir, folder: folder)
        var env = box.env
        env.processEnv = [
            "PATH": box.home.appendingPathComponent("tools").path + ":/usr/bin:/bin", "HC_LOG": w.hcLog.path,
            "HC_LS": herdrDir.appendingPathComponent("ls.json").path, "HC_DIR": herdrDir.path, "ORCA_LOG": w.orcaLog.path,
            "ORCA_DIR": orcaDir.path, "STEP_LOG": box.root.appendingPathComponent("steps.log").path, "XDG_CONFIG_HOME": box.home.appendingPathComponent(".config").path,
        ].merging(extra) { $1 }
        var out = w
        out.env = env
        try w.write(orcaDir, "worktrees.json", """
            {"result":{"worktrees":[{"id":"r1::\(folder)","repoId":"r1","path":"\(folder)","displayName":"main","isMainWorktree":true,"branch":"main"},
              {"id":"r1::/elsewhere/app-wt","repoId":"r1","path":"/elsewhere/app-wt","displayName":"feature","isMainWorktree":false,"branch":"feature"},
              {"id":"r1::/old","repoId":"r1","path":"/old","displayName":"old","isArchived":true}]}}
            """)
        try w.write(orcaDir, "repos.json", """
            {"result":{"repos":[{"id":"r1","path":"\(folder)","displayName":"app","kind":"git"},
              {"id":"r2","path":"/notes","displayName":"Notes","kind":"folder"}]}}
            """)
        try w.write(orcaDir, "agents.json", """
            {"result":{"agents":[{"orcaSessionId":"orca_session_id:aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee","kind":"chat","agent":"claude",
              "state":"working","worktreeId":"r1::\(folder)","title":"Fix the build","lastAssistantMessage":"secret text"}]}}
            """)
        try w.write(orcaDir, "bots.json", """
            {"result":{"bots":[{"id":"b1","name":"Reviewer","agent":"claude","paused":false,"specialty":"Reviews PRs","chats":{"count":3}}]}}
            """)
        try herdrTerminal(w, "t1", status: "idle")
        try w.write(herdrDir, "ls.json", """
            {"terminals":[\(terminalJSON(w, "t1", status: "idle")),
              {"address":"t2","state":"running","cwd":"\(folder)","labels":{"herdr.space":"app","herdr.tab":"shell"},
               "foreground":{"argv":["bash"],"cwd":"\(folder)","pid":4100},"status":{"state":"idle"}},
              {"address":"t3","state":"running","cwd":"/tmp","labels":{},"foreground":{"argv":["claude"],"cwd":"/tmp","pid":4200},
               "status":{"state":"working"}}],"hidden_finished":0}
            """)
        return out
    }

    #if os(macOS)
    /// Orca.app names its command `orca`, and does not put it on the PATH.
    func testFindsTheCommandInsideTheMacApp() throws {
        let box = try Sandbox()
        boxes.append(box)
        var env = box.env
        env.processEnv = ["PATH": box.home.appendingPathComponent("tools").path]
        // Another program named orca on the PATH is never taken, and this run has its own home
        // folder, so an Orca.app in /Applications is not its Orca.
        try box.write("tools/orca", "#!/bin/sh\n", mode: 0o755)
        XCTAssertNil(Orca(env: env).executable())
        let app = "Applications/Orca.app/Contents/Resources/bin/orca"
        try box.write(app, "#!/bin/sh\n", mode: 0o755)
        XCTAssertEqual(Orca(env: env).executable(), box.home.appendingPathComponent(app).path)
        // orca-ide on the PATH still goes first.
        try box.write("tools/orca-ide", "#!/bin/sh\n", mode: 0o755)
        XCTAssertEqual(Orca(env: env).executable(), box.home.appendingPathComponent("tools/orca-ide").path)
    }

    func testTheSharedApplicationsFolderIsOnlyForTheAccountsOwnHome() {
        let home = URL(fileURLWithPath: "/Users/someone")
        let shared = "/Applications/Orca.app/Contents/Resources/bin/orca"
        XCTAssertEqual(Orca.appCommands(home: home, accountHome: "/Users/someone").first, shared)
        XCTAssertFalse(Orca.appCommands(home: home, accountHome: "/Users/other").contains(shared))
        XCTAssertFalse(Orca.appCommands(home: home, accountHome: nil).contains(shared))
    }
    #endif

    private func terminalJSON(_ w: World, _ address: String, status: String) -> String {
        """
        {"address":"\(address)","state":"running","name":"app-docs","keep":true,"cwd":"\(w.folder)","screen":"private screen",
         "labels":{"herdr.space":"app","herdr.tab":"docs","where":"App / 1 · Docs"},
         "foreground":{"argv":["\(w.box.home.path)/.spillover/shims/claude","--permission-mode","bypassPermissions","--resume","\(Self.conversation)"],
           "cwd":"\(w.folder)","pid":4000,"name":"claude"},"status":{"state":"\(status)"}}
        """
    }

    private func herdrTerminal(_ w: World, _ address: String, status: String) throws {
        try w.write(w.herdrDir, "\(address).json", terminalJSON(w, address, status: status))
    }

    /// Stands in for the running chats: the Herdr chat (pid 4000) until it is ended, then the
    /// one Orca's terminal resumes (pid 5000, in terminal term-7) once Orca opened it, and any
    /// `others` (such as the same conversation open elsewhere).
    final class Chats: @unchecked Sendable {
        var ended: [Int32] = []
        var others: [RunningSession] = []
        /// Orca resumes it in its terminal (false: nothing starts there).
        var resumes = true
        let world: World

        init(_ world: World) {
            self.world = world
        }

        func hooks() -> ChatToOrca.Hooks {
            ChatToOrca.Hooks(
                sessions: { [self] in
                    var list = others
                    if !ended.contains(4000) {
                        list.append(
                            RunningSession(
                                pid: 4000, executable: "/usr/bin/claude", cwd: world.folder, configDir: nil, spilloverProfile: nil,
                                startedAt: nil, conversationId: ConnectionsTests.conversation, herdr: HerdrTerminal(id: "t1", socket: nil)))
                    }
                    if resumes, world.orcaCalls.contains(where: { $0.starts(with: ["terminal", "create"]) }), !ended.contains(5000) {
                        list.append(
                            RunningSession(
                                pid: 5000, executable: "/usr/bin/claude", cwd: world.folder, configDir: nil, spilloverProfile: nil,
                                startedAt: nil, conversationId: ConnectionsTests.conversation,
                                orca: OrcaChat(sessionId: nil, structured: false, terminal: "term-7")))
                    }
                    return list
                },
                end: { [self] in
                    ended.append($0.pid)
                    return true
                },
                sleep: { _ in })
        }
    }

    private func mover(_ w: World, _ chats: Chats, attempts: Int = 6) -> ChatToOrca {
        ChatToOrca(env: w.env, hooks: chats.hooks(), attempts: attempts, poll: 0, turnWait: 0.3)
    }

    private func run(_ w: World, _ verb: String, _ target: String? = nil, options: [String: String] = [:], check: Bool = false,
                     reset: Bool = false, force: Bool = false, json: Bool = false, chats: Chats? = nil) async throws -> (Int32, String) {
        var lines: [String] = []
        let chats = chats ?? Chats(w)
        let code = try await ConnectCommand.run(
            verb: verb, target: target, options: options, reset: reset, check: check, force: force, json: json,
            connections: Connections(env: w.env), mover: { self.mover(w, chats) }, moves: ConnectionMoveStore(env: w.env),
            home: w.box.home.path, line: { lines.append($0) })
        return (code, lines.joined(separator: "\n"))
    }

    private func assertUsageError(_ w: World, _ verb: String, _ target: String? = nil, options: [String: String] = [:], check: Bool = false) async {
        do {
            _ = try await run(w, verb, target, options: options, check: check)
            XCTFail("expected a usage error")
        } catch is ConnectCommand.UsageError {
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    /// The Herdr chat's conversation as Claude keeps it: idle (its turn ended), or `text`.
    private func transcript(_ w: World, _ text: String = #"{"type":"assistant","message":{"stop_reason":"end_turn","content":[]}}"#) throws {
        let url = try w.box.write(".claude/projects/\(ConversationStore.projectKey(cwd: w.folder))/\(Self.conversation).jsonl", text + "\n")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-120)], ofItemAtPath: url.path)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(text.utf8))
    }

    private func orcaProfile(_ w: World, _ id: String, active: Bool = false) throws {
        try w.box.write(".config/orca/profiles/\(id)/profile-state.db", "")
        if active { try w.box.write(".config/orca/orca-profile-index.json", #"{"activeProfileId":"\#(id)","profiles":[{"id":"\#(id)"}]}"#) }
    }

    // MARK: Detection and choices

    func testFindsHerdrAndOrcaByThemselves() throws {
        let w = try world()
        try orcaProfile(w, "p1", active: true)
        let herdr = Connections(env: w.env).check(.herdr)
        XCTAssertEqual(herdr.settings.first { $0.key == "hc" }?.source, "found")
        XCTAssertEqual(herdr.settings.first { $0.key == "hc" }?.value, w.box.home.appendingPathComponent("tools/hc").path)
        let orca = Connections(env: w.env).check(.orca)
        XCTAssertEqual(orca.settings.first { $0.key == "data" }?.value, w.box.home.appendingPathComponent(".config/orca").path)
        XCTAssertEqual(orca.settings.first { $0.key == "data" }?.source, "found")
        XCTAssertEqual(orca.settings.first { $0.key == "profile" }?.value, "p1")
        XCTAssertEqual(orca.settings.first { $0.key == "cli" }?.source, "found")
    }

    func testChoicesOverrideWhatIsFoundAndAreSavedOwnerOnly() async throws {
        let w = try world()
        try orcaProfile(w, "p1", active: true)
        try orcaProfile(w, "p2")
        let otherHc = try w.box.write("elsewhere/hc", Self.fakeHc, mode: 0o755)
        let (code, _) = try await run(w, "herdr", options: ["hc": otherHc.path, "socket": "~/herdr.sock"])
        XCTAssertEqual(code, 0)
        let (orcaCode, _) = try await run(w, "orca", options: ["profile": "p2"])
        XCTAssertEqual(orcaCode, 0)

        let saved = ConnectionSettingsStore(env: w.env).load()
        XCTAssertEqual(saved.herdr.hc, otherHc.path)
        XCTAssertEqual(saved.herdr.socket, w.box.home.path + "/herdr.sock")
        XCTAssertEqual(saved.orca.profile, "p2")
        XCTAssertEqual(SafeFS.permissions(of: ConnectionSettingsStore(env: w.env).file), 0o600)
        XCTAssertEqual(Herdr(env: w.env).executable(), otherHc.path)
        XCTAssertEqual(Orca(env: w.env).paths.activeProfile(), OrcaPaths.ActiveProfile(id: "p2", source: "chosen"))
        // The chosen socket reaches hc when no terminal names one.
        XCTAssertNotNil(w.hcCalls.first { $0.starts(with: ["server", "status"]) })

        let report = Connections(env: w.env).check(.herdr)
        XCTAssertEqual(report.settings.first { $0.key == "hc" }?.source, "chosen")
        XCTAssertEqual(report.settings.first { $0.key == "socket" }?.source, "chosen")

        // An empty value goes back to finding it; --reset clears every choice for the tool.
        _ = try await run(w, "herdr", options: ["hc": ""])
        XCTAssertNil(ConnectionSettingsStore(env: w.env).load().herdr.hc)
        XCTAssertNotNil(ConnectionSettingsStore(env: w.env).load().herdr.socket)
        _ = try await run(w, "herdr", reset: true)
        XCTAssertEqual(ConnectionSettingsStore(env: w.env).load().herdr, .init())
        XCTAssertEqual(ConnectionSettingsStore(env: w.env).load().orca.profile, "p2")
    }

    func testBadChoicesAreRefusedAndNothingIsSaved() async throws {
        let w = try world()
        let (code, out) = try await run(w, "herdr", options: ["hc": "relative/hc"])
        XCTAssertEqual(code, 4)
        XCTAssertTrue(out.contains("absolute path"), out)
        let (code2, out2) = try await run(w, "orca", options: ["profile": "../x"])
        XCTAssertEqual(code2, 4)
        XCTAssertTrue(out2.contains("not an Orca profile id"), out2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ConnectionSettingsStore(env: w.env).file.path))
        await assertUsageError(w, "herdr", options: ["hc": "/x"], check: true)
    }

    func testAChosenCommandThatIsMissingIsReported() throws {
        let w = try world()
        try ConnectionSettingsStore(env: w.env).save(.init(herdr: .init(hc: "/nowhere/hc")))
        let report = Connections(env: w.env).check(.herdr)
        XCTAssertFalse(report.reachable)
        XCTAssertEqual(report.reason, "/nowhere/hc is not an executable file")
        XCTAssertTrue(w.hcCalls.isEmpty)
    }

    // MARK: Checking

    func testHerdrCheckListsSpacesTabsAndChatsWithTheirAccounts() async throws {
        let w = try world()
        let work = try ProfileStore(env: w.env).create(displayName: "work")
        try RouteStore(env: w.env).set(folder: w.folder, profileId: work.id, knownProfileIDs: [work.id])

        let (code, text) = try await run(w, "herdr", check: true)
        XCTAssertEqual(code, 0)
        XCTAssertTrue(text.hasPrefix("Herdr 0.1.23 is reachable: 2 spaces, 3 chats."), text)
        XCTAssertTrue(text.contains("  app  ~/src/app  → work"), text)
        XCTAssertTrue(text.contains("t1        Docs  [docs]  claude  idle  (can move to Orca)"), text)
        XCTAssertFalse(text.contains("private screen"))

        let (jsonCode, json) = try await run(w, "herdr", check: true, json: true)
        XCTAssertEqual(jsonCode, 0)
        let report = try decode(ConnectionReport.self, json)
        XCTAssertTrue(report.reachable)
        XCTAssertEqual(report.version, "0.1.23")
        XCTAssertEqual(report.spaces.map(\.name), ["app", "Other"])
        let app = report.spaces[0]
        XCTAssertEqual(app.folder, w.folder)
        XCTAssertEqual(app.account?.profileId, work.id)
        XCTAssertEqual(app.account?.source, "route")
        XCTAssertEqual(app.chats.map(\.id), ["t1", "t2"])
        XCTAssertEqual(app.chats[0].conversationId, Self.conversation)
        XCTAssertEqual(app.chats[0].kind, "claude")
        XCTAssertTrue(app.chats[0].movable)
        XCTAssertEqual(app.chats[1].kind, "bash")
        XCTAssertFalse(app.chats[1].movable)
        // A working chat in an unrouted folder: listed, not movable.
        let other = report.spaces[1].chats[0]
        XCTAssertEqual(other.account?.source, "unrouted")
        XCTAssertFalse(other.movable)
        // Only read-only commands were run.
        XCTAssertEqual(Set(w.hcCalls.map { $0[0] }), ["server", "ls"])
        // --check saves nothing.
        XCTAssertFalse(FileManager.default.fileExists(atPath: ConnectionSettingsStore(env: w.env).file.path))
    }

    func testHerdrUnreachableSaysWhy() async throws {
        let w = try world(extra: ["HC_DOWN": "1"])
        let (code, text) = try await run(w, "herdr", check: true)
        XCTAssertEqual(code, 1)
        XCTAssertTrue(text.hasPrefix("Herdr is not reachable: herdr-core did not answer"), text)
        XCTAssertTrue(text.contains("herdr-core is not running"), text)
        let (_, json) = try await run(w, "herdr", check: true, json: true)
        let report = try decode(ConnectionReport.self, json)
        XCTAssertFalse(report.reachable)
        XCTAssertNotNil(report.reason)
        XCTAssertTrue(report.spaces.isEmpty)

        var gone = w
        gone.env.processEnv["PATH"] = "/usr/bin:/bin"
        gone.env.home = w.box.root.appendingPathComponent("nohome")
        let missing = Connections(env: gone.env).check(.herdr)
        XCTAssertEqual(missing.reason, "Herdr's hc command was not found on PATH or in ~/.local/bin")
    }

    private func check(_ w: World, _ tool: ConnectionReport.Tool, withTools: Bool) -> ConnectionReport {
        var env = w.env
        if !withTools { env.processEnv["PATH"] = "/usr/bin:/bin" }
        return Connections(env: env).check(tool)
    }

    /// Not installed is no error: told by `notFound`, per tool, and without running anything.
    func testHerdrThatIsNotInstalledIsNotFound() throws {
        let w = try world()
        let herdr = check(w, .herdr, withTools: false)
        XCTAssertTrue(herdr.notFound)
        XCTAssertFalse(herdr.reachable)
        XCTAssertEqual(herdr.message, "Herdr: not found")
        XCTAssertNotNil(herdr.reason)
        XCTAssertEqual(w.hcCalls, [])
        // Only Orca is installed.
        try FileManager.default.removeItem(at: w.box.home.appendingPathComponent("tools/hc"))
        XCTAssertTrue(check(w, .herdr, withTools: true).notFound)
        let orca = check(w, .orca, withTools: true)
        XCTAssertTrue(orca.reachable)
        XCTAssertFalse(orca.notFound)
    }

    func testOrcaThatIsNotInstalledIsNotFound() throws {
        try XCTSkipIf(
            FileManager.default.isExecutableFile(atPath: "/opt/orca-server/bin/orca-ide"),
            "The Orca server package is installed here, and is found whatever the home is.")
        let w = try world()
        let orca = check(w, .orca, withTools: false)
        XCTAssertTrue(orca.notFound)
        XCTAssertFalse(orca.reachable)
        XCTAssertEqual(orca.message, "Orca: not found")
        XCTAssertEqual(w.orcaCalls, [])
        // Only Herdr is installed.
        try FileManager.default.removeItem(at: w.box.home.appendingPathComponent("tools/orca-ide"))
        XCTAssertTrue(check(w, .orca, withTools: true).notFound)
        XCTAssertTrue(check(w, .herdr, withTools: true).reachable)
        // Its data is here but its command is not: it is installed, so that is worth saying.
        try orcaProfile(w, "p1", active: true)
        XCTAssertFalse(check(w, .orca, withTools: false).notFound)
    }

    func testAnErrorIsNotNotFound() async throws {
        // Installed but not answering.
        let w = try world(extra: ["HC_DOWN": "1", "ORCA_DOWN": "1"])
        for tool in ConnectionReport.Tool.allCases {
            let report = Connections(env: w.env).check(tool)
            XCTAssertFalse(report.reachable)
            XCTAssertFalse(report.notFound)
            XCTAssertTrue(report.message.contains("is not reachable"), report.message)
        }
        let (_, json) = try await run(w, "herdr", check: true, json: true)
        XCTAssertTrue(json.contains(#""notFound" : false"#), json)
        // A chosen path that is no executable file, also when the tool is nowhere else.
        try ConnectionSettingsStore(env: w.env).save(.init(herdr: .init(hc: "/gone/hc"), orca: .init(cli: "/gone/orca-ide")))
        for tool in ConnectionReport.Tool.allCases {
            let report = Connections(env: w.env).check(tool)
            XCTAssertFalse(report.notFound)
            XCTAssertTrue(report.message.contains("is not an executable file"), report.message)
        }
    }

    func testOrcaCheckListsWorkspacesChatsAndBotsWithAccounts() async throws {
        let w = try world()
        try orcaProfile(w, "p1", active: true)
        let work = try ProfileStore(env: w.env).create(displayName: "work")
        try RouteStore(env: w.env).set(folder: w.folder, profileId: work.id, knownProfileIDs: [work.id])

        let (code, json) = try await run(w, "orca", check: true, json: true)
        XCTAssertEqual(code, 0)
        let report = try decode(ConnectionReport.self, json)
        XCTAssertEqual(report.version, "1.4.0")
        // Workspaces with chats first; archived ones left out; a folder project is a workspace too.
        XCTAssertEqual(report.spaces.map(\.name), ["app", "app / feature", "Notes"])
        XCTAssertEqual(report.spaces[0].id, "r1::\(w.folder)")
        XCTAssertEqual(report.spaces[0].account?.name, "work")
        XCTAssertEqual(report.spaces[0].chats.first?.title, "Fix the build")
        XCTAssertEqual(report.spaces[0].chats.first?.id, "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")
        XCTAssertEqual(report.spaces[2].account?.source, "unrouted")
        XCTAssertEqual(report.bots, [.init(id: "b1", name: "Reviewer", agent: "claude", purpose: "Reviews PRs", paused: false, chats: 3)])
        XCTAssertFalse(json.contains("secret text"))

        let (_, text) = try await run(w, "orca", check: true)
        XCTAssertTrue(text.hasPrefix("Orca 1.4.0 is reachable: 3 workspaces, 1 chat, 1 bot."), text)
        XCTAssertTrue(text.contains("  Profile:          p1 (found)"), text)
        XCTAssertTrue(text.contains("Reviewer  (claude, 3 chats)  Reviews PRs"), text)
        // Only read-only commands were run.
        XCTAssertTrue(w.orcaCalls.allSatisfy { ["status", "worktree", "repo", "agent", "bot"].contains($0[0]) && $0.contains("--json") })
        XCTAssertFalse(w.orcaCalls.contains { $0.starts(with: ["agent", "send"]) })
    }

    func testOrcaUnreachableSaysWhy() async throws {
        let w = try world(extra: ["ORCA_DOWN": "1"])
        let (code, text) = try await run(w, "orca", check: true)
        XCTAssertEqual(code, 1)
        XCTAssertTrue(text.hasPrefix("Orca is not reachable: Orca's runtime is not running"), text)
        try ConnectionSettingsStore(env: w.env).save(.init(orca: .init(profile: "gone")))
        let report = Connections(env: w.env).check(.orca)
        XCTAssertFalse(report.reachable)
        XCTAssertTrue(report.reason?.contains("profile gone has no state database") ?? false)
    }


    // MARK: Moving a Herdr chat into Orca

    static let ready = ["╭────╮", "│ >  │", "╰────╯", "  ⏵⏵ bypass permissions on (shift+tab to cycle)"]

    private func line(_ w: World, prompt: String? = nil) -> String {
        let shim = w.box.home.appendingPathComponent(".spillover/shims/claude").path
        return "cd -- '\(w.folder)' && '\(shim)' --permission-mode 'bypassPermissions' --resume \(Self.conversation)"
            + (prompt.map { " '\($0)'" } ?? "")
    }

    private func steps(_ w: World) throws -> [String] {
        try String(contentsOf: w.box.root.appendingPathComponent("steps.log"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
            .filter { !$0.hasPrefix("orca status") && !$0.hasSuffix("list") && $0 != "orca terminal read" && $0 != "hc get --json" }
    }

    func testMoveHerdrChatIntoOrca() async throws {
        let w = try world()
        try transcript(w)
        try w.screens([
            ["Resuming…"],
            ["Install this LSP plugin?", "Swift language support", "❯ 1. Yes, install", "  2. No", "Esc to cancel"],
            Self.ready,
        ])
        let chats = Chats(w)
        let (code, json) = try await run(w, "move", "t1", json: true, chats: chats)
        XCTAssertEqual(code, 0, json)
        let record = try decode(ConnectionMoveRecord.self, json)
        XCTAssertEqual(record.status, .moved)
        XCTAssertNil(record.warning)
        XCTAssertEqual(record.orcaTerminal, "term-7")
        XCTAssertEqual(record.orcaWorkspace, "id:r1::\(w.folder)")
        XCTAssertEqual(record.title, "Docs")
        XCTAssertFalse(record.forced)
        XCTAssertEqual(
            record.herdrSnapshot,
            Herdr.Snapshot(
                name: "app-docs", labels: ["herdr.space": "app", "herdr.tab": "docs"], keep: true,
                claudeOptions: ["--permission-mode", "bypassPermissions"]))

        // Only the Herdr chat was ended; the one Orca resumed keeps running.
        XCTAssertEqual(chats.ended, [4000])
        let create = try XCTUnwrap(w.orcaCalls.first { $0.starts(with: ["terminal", "create"]) })
        XCTAssertEqual(
            create, ["terminal", "create", "--worktree=id:r1::\(w.folder)", "--title=Docs", "--command=\(line(w))", "--json"])
        // The plugin offer was declined (Escape), once; nothing else was typed.
        let sends = w.orcaCalls.filter { $0.starts(with: ["terminal", "send"]) }
        XCTAssertEqual(sends, [["terminal", "send", "--terminal=term-7", "--text=\u{1B}", "--json"]])
        XCTAssertFalse(w.orcaCalls.contains { $0.starts(with: ["terminal", "close"]) })
        // In order: Orca resumes it, then the Herdr tab is removed.
        XCTAssertEqual(try steps(w), ["orca terminal create", "orca terminal send", "hc kill t1", "hc rm t1"])

        let saved = ConnectionMoveStore(env: w.env).all()
        XCTAssertEqual(saved.map(\.status), [.moved])
        XCTAssertEqual(SafeFS.permissions(of: ConnectionMoveStore(env: w.env).file), 0o600)
        let (_, list) = try await run(w, "moves")
        XCTAssertTrue(list.hasPrefix("moved: Docs (t1, app / docs) in ~/src/app → Orca terminal term-7"), list)
    }

    func testDialogWordsInTheConversationAreNotAnswered() async throws {
        let w = try world()
        try transcript(w)
        // Claude redraws the conversation on resume: its text talks about the dialogs, numbered too.
        try w.screens([[
            "> Why did it say Copy this session to work? Do you trust the files in this folder?",
            "⏺ Claude shows these when it resumes:", "  1. Copy this session to work", "  2. Go Back",
            "Install this LSP plugin? appears for Swift.",
        ] + Self.ready])
        let chats = Chats(w)
        let (code, json) = try await run(w, "move", "t1", json: true, chats: chats)
        XCTAssertEqual(code, 0, json)
        XCTAssertFalse(w.orcaCalls.contains { $0.starts(with: ["terminal", "send"]) })
        XCTAssertEqual(chats.ended, [4000])
    }

    func testATrustOrAccountQuestionInOrcaPutsTheChatBack() async throws {
        for question in [
            ["Do you trust the files in this folder?", "❯ 1. Yes, proceed", "  2. No, exit"],
            ["This session belongs to another account.", "❯ 1. Go back", "  2. Start new", "  3. Copy to work and continue"],
            ["Pick a theme", "❯ 1. Dark", "  2. Light"],
        ] {
            let w = try world()
            try transcript(w)
            try w.screens([question])
            let chats = Chats(w)
            let (code, json) = try await run(w, "move", "t1", json: true, chats: chats)
            XCTAssertEqual(code, 1, json)
            let record = try decode(ConnectionMoveRecord.self, json)
            XCTAssertEqual(record.status, .rolledBack)
            XCTAssertTrue(record.reason?.contains("resumed in its Herdr terminal") ?? false, record.reason ?? "")
            // Nothing was typed into the question; only the copy in Orca's terminal was ended.
            XCTAssertFalse(w.orcaCalls.contains { $0.starts(with: ["terminal", "send"]) })
            XCTAssertEqual(chats.ended, [4000, 5000])
            XCTAssertTrue(w.orcaCalls.contains(["terminal", "close", "--terminal=term-7", "--json"]))
            // Back in Herdr with claude's options.
            XCTAssertEqual(w.hcCalls.last, ["send", "t1", line(w)])
            XCTAssertFalse(w.hcCalls.contains { $0.first == "rm" })
        }
    }

    func testABusyChatIsNotMovedWithoutForce() async throws {
        let w = try world()
        try transcript(w)
        try herdrTerminal(w, "t1", status: "working")
        let chats = Chats(w)
        let (code, json) = try await run(w, "move", "t1", json: true, chats: chats)
        XCTAssertEqual(code, 3)
        XCTAssertTrue(json.contains("\"outcome\" : \"busy\""), json)
        XCTAssertTrue(chats.ended.isEmpty)
        XCTAssertTrue(w.orcaCalls.allSatisfy { $0[0] != "terminal" })
        XCTAssertTrue(ConnectionMoveStore(env: w.env).all().isEmpty)
    }

    func testABackgroundTaskKeepsTheChatWhereItIs() async throws {
        let w = try world()
        let task = #"{"type":"user","timestamp":"2026-10-27T21:58:08.100Z","toolUseResult":{"isAsync":true,"agentId":"a1"}}"#
        try transcript(w, task + "\n" + #"{"type":"assistant","message":{"stop_reason":"end_turn","content":[]}}"#)
        let chats = Chats(w)
        let (code, json) = try await run(w, "move", "t1", json: true, chats: chats)
        XCTAssertEqual(code, 3, json)
        XCTAssertTrue(json.contains("background task"), json)
        XCTAssertTrue(chats.ended.isEmpty)
        XCTAssertTrue(ConnectionMoveStore(env: w.env).all().isEmpty)
    }

    func testAChatThatStartsWorkingDuringTheCopyIsNotEnded() async throws {
        let w = try world()
        try transcript(w)
        // hc says idle when the move starts, then working.
        try w.write(w.herdrDir, "t1.1.json", terminalJSON(w, "t1", status: "idle"))
        try herdrTerminal(w, "t1", status: "working")
        let chats = Chats(w)
        let (code, json) = try await run(w, "move", "t1", json: true, chats: chats)
        XCTAssertEqual(code, 3, json)
        XCTAssertTrue(chats.ended.isEmpty)
        XCTAssertTrue(w.orcaCalls.allSatisfy { $0[0] != "terminal" })
    }

    func testForceMovesABusyChatAndTellsItToContinue() async throws {
        let w = try world()
        try transcript(w, #"{"type":"assistant","message":{"stop_reason":"tool_use"}}"#)
        try herdrTerminal(w, "t1", status: "working")
        try w.screens([Self.ready])
        let chats = Chats(w)
        let (code, json) = try await run(w, "move", "t1", force: true, json: true, chats: chats)
        XCTAssertEqual(code, 0, json)
        XCTAssertTrue(try decode(ConnectionMoveRecord.self, json).forced)
        let create = try XCTUnwrap(w.orcaCalls.first { $0.starts(with: ["terminal", "create"]) })
        XCTAssertEqual(create[4], "--command=\(line(w, prompt: ChatToOrca.continueMessage))")
    }

    func testOtherTerminalsAndSecondMovesAreRefused() async throws {
        let w = try world()
        try transcript(w)
        try w.write(w.herdrDir, "t2.json", #"{"address":"t2","foreground":{"argv":["bash"]},"status":{"state":"idle"}}"#)
        let notClaude = try await run(w, "move", "t2").0
        XCTAssertEqual(notClaude, 4)
        let missing = try await run(w, "move", "t404").0
        XCTAssertEqual(missing, 4)
        await assertUsageError(w, "move", nil)
        var down = w
        down.env.processEnv["ORCA_DOWN"] = "1"
        let (code, text) = try await run(down, "move", "t1")
        XCTAssertEqual(code, 4)
        XCTAssertTrue(text.contains("start Orca first"), text)

        // A move of the same conversation under way elsewhere (Auto, the app, another command).
        let held = try XCTUnwrap(try ChatMover.lockMove(of: Self.conversation, env: w.env))
        let chats = Chats(w)
        let (busy, said) = try await run(w, "move", "t1", chats: chats)
        XCTAssertEqual(busy, 4)
        XCTAssertTrue(said.contains("Another move of this chat"), said)
        XCTAssertTrue(chats.ended.isEmpty)
        held.release()
        XCTAssertTrue(ConnectionMoveStore(env: w.env).all().isEmpty)
    }

    func testRollsBackWhenOrcaCannotResumeIt() async throws {
        let w = try world(extra: ["ORCA_CREATE_FAIL": "1"])
        try transcript(w)
        let chats = Chats(w)
        let (code, json) = try await run(w, "move", "t1", json: true, chats: chats)
        XCTAssertEqual(code, 1)
        let record = try decode(ConnectionMoveRecord.self, json)
        XCTAssertEqual(record.status, .rolledBack)
        XCTAssertTrue(record.reason?.contains("Orca did not open a terminal") ?? false, record.reason ?? "")
        XCTAssertEqual(w.hcCalls.last, ["send", "t1", line(w)])
        XCTAssertFalse(w.hcCalls.contains { $0[0] == "rm" || $0[0] == "kill" })
        XCTAssertEqual(ConnectionMoveStore(env: w.env).all().map(\.status), [.rolledBack])
    }

    func testRollbackRestoresTheTerminalWhenItIsGone() async throws {
        // Its terminal ended with claude: the chat comes back in a new one with its name, labels,
        // keep setting and options, and a forced chat is told to go on.
        let w = try world(extra: ["ORCA_CREATE_FAIL": "1", "HC_SEND_FAIL": "1"])
        try transcript(w)
        try herdrTerminal(w, "t1", status: "working")
        let chats = Chats(w)
        let (code, json) = try await run(w, "move", "t1", force: true, json: true, chats: chats)
        XCTAssertEqual(code, 1, json)
        let shim = w.box.home.appendingPathComponent(".spillover/shims/claude").path
        XCTAssertEqual(
            w.hcCalls.last,
            ["run", "--bg", "--no-parent", "--cwd", w.folder, "--name", "app-docs", "--label", "herdr.space=app", "--label",
             "herdr.tab=docs", "--keep", "--", shim, "--permission-mode", "bypassPermissions", "--resume", Self.conversation,
             ChatToOrca.backMessage])
    }

    func testRollsBackWhenClaudeNeverGetsReadyOrIsNotInOrcasTerminal() async throws {
        for elsewhere in [false, true] {
            let w = try world()
            try transcript(w)
            try w.screens([elsewhere ? Self.ready : ["Loading…"]])
            let chats = Chats(w)
            if elsewhere {
                // The same conversation is open somewhere else (an editor), and nothing started in
                // Orca's terminal: that is no proof, and that chat is never ended.
                chats.resumes = false
                chats.others = [
                    RunningSession(
                        pid: 6000, executable: "/usr/bin/claude", cwd: w.folder, configDir: nil, spilloverProfile: nil, startedAt: nil,
                        conversationId: Self.conversation)
                ]
            }
            let (code, json) = try await run(w, "move", "t1", json: true, chats: chats)
            XCTAssertEqual(code, 1, json)
            XCTAssertEqual(try decode(ConnectionMoveRecord.self, json).status, .rolledBack)
            XCTAssertEqual(chats.ended, elsewhere ? [4000] : [4000, 5000])
            XCTAssertEqual(w.orcaCalls.last, ["terminal", "close", "--terminal=term-7", "--json"])
            XCTAssertEqual(w.hcCalls.last?.first, "send")
            XCTAssertFalse(w.hcCalls.contains { $0[0] == "rm" })
        }
    }

    func testOnceInOrcaAVanishedOrStuckHerdrTabNeverUndoesTheMove() async throws {
        for (extra, warned) in [(["HC_VANISH": "1"], false), (["HC_RM_FAIL": "1"], true)] {
            let w = try world(extra: extra)
            try transcript(w)
            try w.screens([Self.ready])
            let chats = Chats(w)
            let (code, json) = try await run(w, "move", "t1", json: true, chats: chats)
            XCTAssertEqual(code, 0, json)
            let record = try decode(ConnectionMoveRecord.self, json)
            XCTAssertEqual(record.status, .moved)
            XCTAssertEqual(record.warning != nil, warned, record.warning ?? "")
            XCTAssertEqual(chats.ended, [4000])
            XCTAssertFalse(w.orcaCalls.contains { $0.starts(with: ["terminal", "close"]) })
            XCTAssertFalse(w.hcCalls.contains { $0.first == "send" || $0.first == "run" })
        }
    }

    func testAMoveCutOffByAQuitIsSettled() throws {
        let w = try world()
        let store = ConnectionMoveStore(env: w.env)
        let started = ConnectionMoveRecord(
            id: "m1", conversationId: Self.conversation, folder: w.folder, herdrTerminal: "t1", herdrSocket: nil, space: nil, tab: nil,
            title: "Docs", claudeOptions: [], herdrSnapshot: nil, account: nil, orcaWorkspace: nil, orcaTerminal: nil, forced: false,
            status: .started, reason: nil, warning: nil, startedAt: Date(), finishedAt: nil)
        try store.save(started)
        // Still under way (its lock is held): left alone.
        let held = try XCTUnwrap(try ChatMover.lockMove(of: Self.conversation, env: w.env))
        XCTAssertEqual(store.settle(), 0)
        XCTAssertEqual(store.all().map(\.status), [.started])
        held.release()
        XCTAssertEqual(store.settle(), 1)
        XCTAssertEqual(store.all().map(\.status), [.failed])
        XCTAssertTrue(store.all()[0].reason?.contains("claude --resume \(Self.conversation)") ?? false)
    }

    func testTheMoveLockIsSharedWithEveryOtherMove() async throws {
        // A move to Orca holds the conversation; Auto (or the app) moving the same chat is refused.
        let w = try world()
        try transcript(w)
        let held = try XCTUnwrap(try ChatMover.lockMove(of: Self.conversation, env: w.env))
        XCTAssertTrue(ChatMover.isMoving(Self.conversation, env: w.env))
        let session = RunningSession(
            pid: 999_999, executable: "/usr/bin/claude", cwd: w.folder, configDir: nil, spilloverProfile: nil, startedAt: nil,
            conversationId: Self.conversation)
        let request = MoveRequest(
            session: session, conversationId: Self.conversation, cwd: w.folder, source: .builtInDefault(), target: .builtInDefault())
        do {
            _ = try await ChatMover(env: w.env).perform(
                request, automatic: true, profiles: [], stillBehind: { true }, stopsWork: { false }, switching: {}, poll: 0.01,
                maxWait: 0.1, end: { _ in XCTFail("must not end"); return true })
            XCTFail("expected alreadyMoving")
        } catch MoveFailure.alreadyMoving {}
        held.release()
        XCTAssertFalse(ChatMover.isMoving(Self.conversation, env: w.env))
    }

    func testTheScannerKeepsTheOrcaTerminalAChatRunsIn() {
        let ancestors = [ProcessAncestor(name: "orca-terminal-host", path: "/opt/orca-server/lib/orca-terminal-host")]
        XCTAssertTrue(SessionScanner.keptVariables.contains(Orca.terminalKey))
        XCTAssertEqual(Orca.chat(environment: [Orca.terminalKey: "term-7"], ancestors: ancestors)?.terminal, "term-7")
        XCTAssertNil(Orca.chat(environment: [:], ancestors: ancestors)?.terminal)
    }

    // MARK: Pure rules

    func testClaudeScreenReadsOnlyARealDialogAtTheBottom() {
        XCTAssertEqual(ClaudeScreen.read(Self.ready), .ready)
        XCTAssertEqual(ClaudeScreen.read(["> hi", "? for shortcuts"]), .ready)
        XCTAssertEqual(
            ClaudeScreen.read(["Install this LSP plugin?", "❯ 1. Yes", "  2. No"]), .dialog(.lspPlugin))
        XCTAssertEqual(
            ClaudeScreen.read(["Make auto mode your default?", "  1. Yes", "❯ 2. No", "", "Enter to confirm · Esc to cancel"]),
            .dialog(.autoModeDefault))
        XCTAssertEqual(
            ClaudeScreen.read(["│ Do you trust the files in this folder?", "│ ❯ 1. Yes, proceed", "│   2. No, exit", "╰───╯"]),
            .dialog(.folderTrust))
        XCTAssertEqual(
            ClaudeScreen.read(["Copy this session to Acme?", "❯ 1. Copy", "  2. Go Back"]), .dialog(.accountChoice))
        XCTAssertEqual(ClaudeScreen.read(["What now?", "❯ 1. This", "  2. That"]), .dialog(.other("What now?")))
        // Not dialogs: a numbered list without the selection marker, one too far from the bottom,
        // numbers out of order, or a single option.
        XCTAssertEqual(ClaudeScreen.read(["Do you trust the files in this folder?", "1. Yes", "2. No"]), .waiting)
        XCTAssertEqual(
            ClaudeScreen.read(["Do you trust the files?", "❯ 1. Yes", "  2. No", "a", "b", "c", "d"]), .waiting)
        XCTAssertEqual(ClaudeScreen.read(["Do you trust?", "❯ 2. Yes", "  3. No"]), .waiting)
        XCTAssertEqual(ClaudeScreen.read(["Do you trust?", "❯ 1. Yes"]), .waiting)
        XCTAssertEqual(ClaudeScreen.read([]), .waiting)
        XCTAssertTrue(ClaudeScreen.Dialog.lspPlugin.isDeclined)
        XCTAssertFalse(ClaudeScreen.Dialog.folderTrust.isDeclined)
    }

    func testTheHerdrChatIsFoundByTerminalSocketAndPid() {
        func s(_ pid: Int32, _ id: String, _ socket: String?, orca: Bool = false) -> RunningSession {
            RunningSession(
                pid: pid, executable: "/usr/bin/claude", cwd: "/w", configDir: nil, spilloverProfile: nil, startedAt: nil,
                conversationId: Self.conversation, herdr: HerdrTerminal(id: id, socket: socket),
                orca: orca ? OrcaChat(sessionId: nil, structured: false, terminal: "x") : nil)
        }
        let sessions = [s(4000, "t1", "/run/a.sock"), s(4001, "t1", "/run/b.sock"), s(4002, "t2", nil)]
        func info(_ pid: Int32?) -> Herdr.TerminalInfo {
            Herdr.TerminalInfo(
                address: "t1", name: nil, cwd: "/w", state: "running", status: "idle", space: nil, tab: nil, place: nil,
                argv: ["claude"], pid: pid)
        }
        XCTAssertEqual(ChatToOrca.session(for: info(4001), socket: nil, among: sessions)?.pid, 4001)
        XCTAssertEqual(ChatToOrca.session(for: info(nil), socket: "/run/b.sock", among: sessions)?.pid, 4001)
        // The same address on two cores, and nothing else to tell them apart: neither.
        XCTAssertNil(ChatToOrca.session(for: info(nil), socket: nil, among: sessions))
        XCTAssertNil(ChatToOrca.session(for: info(4001), socket: "/run/a.sock", among: sessions))
        XCTAssertNil(ChatToOrca.session(for: info(4003), socket: nil, among: [s(4003, "t1", nil, orca: true)]))
    }

    func testWorkspaceTitleAndRestartRules() {
        let ws = [
            Orca.Workspace(id: "r::/w", repoId: "r", name: "w", path: "/w", branch: nil),
            Orca.Workspace(id: "r::/w/App", repoId: "r", name: "app", path: "/w/App", branch: nil),
        ]
        XCTAssertEqual(ChatToOrca.workspace(for: "/w/App", in: ws, caseInsensitive: false), "id:r::/w/App")
        XCTAssertEqual(ChatToOrca.workspace(for: "/w/app/sub", in: ws, caseInsensitive: true), "id:r::/w/App")
        XCTAssertEqual(ChatToOrca.workspace(for: "/w/apple", in: ws, caseInsensitive: false), "id:r::/w")
        XCTAssertEqual(ChatToOrca.workspace(for: "/x", in: ws, caseInsensitive: false), "path:/x")

        XCTAssertEqual(Orca.tabTitle("--Docs\u{1B}[31m\n"), "Docs[31m")
        XCTAssertEqual(Orca.tabTitle(" - "), "Claude")
        XCTAssertEqual(Orca.tabTitle(String(repeating: "a", count: 200)).count, 80)

        let id = Self.conversation
        XCTAssertEqual(
            Herdr.restartLine(claude: "/h/claude", cwd: "/w/app", conversationId: id, options: ["--model", "opus[1m]", "--dangerously-skip-permissions"], prompt: "Go on."),
            "cd -- '/w/app' && '/h/claude' --model 'opus[1m]' --dangerously-skip-permissions --resume \(id) 'Go on.'")
        XCTAssertNil(Herdr.restartLine(claude: "/h/claude", cwd: "/w/app", conversationId: id, prompt: "it's"))
        XCTAssertNil(Herdr.restartLine(claude: "/h/claude", cwd: "/w/app", conversationId: id, options: ["--model", "a b"]))
        XCTAssertEqual(
            Herdr.parseSnapshot(#"""
                {"state":"running","name":"app-docs","keep":true,"labels":{"herdr.space":"app","where":"App / 1"},
                 "argv":["bash"],"foreground":{"argv":["claude","--model","sonnet","--resume","x"]}}
                """#),
            Herdr.Snapshot(name: "app-docs", labels: ["herdr.space": "app"], keep: true, claudeOptions: ["--model", "sonnet"]))
    }

    func testHerdrTerminalParsing() throws {
        let list = try XCTUnwrap(Herdr.parseTerminals(#"""
            {"terminals":[{"address":"t1","state":"running","cwd":"/a","labels":{"herdr.space":"s","herdr.tab":"tab","where":"S / 1 · Docs"},
              "foreground":{"argv":["/x/claude","--session-id","11111111-2222-4333-8444-555555555555"],"cwd":"/a/b","pid":7},"status":{"state":"done"}},
             {"id":"t2","argv":["bash"]},{"state":"running"}]}
            """#))
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].cwd, "/a/b")
        XCTAssertEqual(list[0].title, "Docs")
        XCTAssertEqual(list[0].conversationId, Self.conversation)
        XCTAssertTrue(list[0].isClaude && list[0].isIdle)
        XCTAssertEqual(list[0].pid, 7)
        XCTAssertEqual(list[1].title, "t2")
        XCTAssertFalse(list[1].isClaude)
        XCTAssertNil(Herdr.parseTerminals("not json"))
    }
}
