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
    /// answers unless `HC_DOWN`; `ls` prints `HC_LS`; `get <t>` prints `$HC_DIR/<t>.json`; `rm`
    /// fails while `HC_RM_FAIL` is set.
    static let fakeHc = """
        #!/bin/sh
        { for a in "$@"; do printf '%s\\037' "$a"; done; printf '\\n'; } >> "$HC_LOG"
        echo "hc $1 $2" >> "$STEP_LOG"
        case "$1" in
          server) if [ -n "$HC_DOWN" ]; then echo "herdr-core is not running" >&2; exit 2; fi
                  echo '{"version":"0.1.23","live":2}' ;;
          ls) cat "$HC_LS" ;;
          get) cat "$HC_DIR/$3.json" 2>/dev/null || { echo "no terminal $3" >&2; exit 3; } ;;
          rm) if [ -n "$HC_RM_FAIL" ]; then echo "cannot remove $2" >&2; exit 3; fi ;;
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

    private func terminalJSON(_ w: World, _ address: String, status: String) -> String {
        """
        {"address":"\(address)","state":"running","name":"app-docs","cwd":"\(w.folder)","screen":"private screen",
         "labels":{"herdr.space":"app","herdr.tab":"docs","where":"App / 1 · Docs"},
         "foreground":{"argv":["\(w.box.home.path)/.spillover/shims/claude","--permission-mode","bypassPermissions","--resume","\(Self.conversation)"],
           "cwd":"\(w.folder)","pid":4000,"name":"claude"},"status":{"state":"\(status)"}}
        """
    }

    private func herdrTerminal(_ w: World, _ address: String, status: String) throws {
        try w.write(w.herdrDir, "\(address).json", terminalJSON(w, address, status: status))
    }

    /// Stands in for the running chats: the Herdr chat until it is ended, then the resumed one
    /// once Orca opened its terminal.
    final class Chats: @unchecked Sendable {
        var ended: [Int32] = []
        let world: World

        init(_ world: World) {
            self.world = world
        }

        func hooks() -> ChatToOrca.Hooks {
            ChatToOrca.Hooks(
                sessions: { [self] in
                    var list: [RunningSession] = []
                    if !ended.contains(4000) {
                        list.append(
                            RunningSession(
                                pid: 4000, executable: "/usr/bin/claude", cwd: world.folder, configDir: nil, spilloverProfile: nil,
                                startedAt: nil, conversationId: ConnectionsTests.conversation, herdr: HerdrTerminal(id: "t1", socket: nil)))
                    }
                    if world.orcaCalls.contains(where: { $0.starts(with: ["terminal", "create"]) }), !ended.contains(5000) {
                        list.append(
                            RunningSession(
                                pid: 5000, executable: "/usr/bin/claude", cwd: world.folder, configDir: nil, spilloverProfile: nil,
                                startedAt: nil, conversationId: ConnectionsTests.conversation))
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
        ChatToOrca(env: w.env, hooks: chats.hooks(), attempts: attempts, poll: 0)
    }

    private func run(_ w: World, _ verb: String, _ target: String? = nil, options: [String: String] = [:], check: Bool = false,
                     reset: Bool = false, force: Bool = false, json: Bool = false, chats: Chats? = nil) throws -> (Int32, String) {
        var lines: [String] = []
        let chats = chats ?? Chats(w)
        let code = try ConnectCommand.run(
            verb: verb, target: target, options: options, reset: reset, check: check, force: force, json: json,
            connections: Connections(env: w.env), mover: { self.mover(w, chats) }, moves: ConnectionMoveStore(env: w.env),
            home: w.box.home.path, line: { lines.append($0) })
        return (code, lines.joined(separator: "\n"))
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

    func testChoicesOverrideWhatIsFoundAndAreSavedOwnerOnly() throws {
        let w = try world()
        try orcaProfile(w, "p1", active: true)
        try orcaProfile(w, "p2")
        let otherHc = try w.box.write("elsewhere/hc", Self.fakeHc, mode: 0o755)
        let (code, _) = try run(w, "herdr", options: ["hc": otherHc.path, "socket": "~/herdr.sock"])
        XCTAssertEqual(code, 0)
        let (orcaCode, _) = try run(w, "orca", options: ["profile": "p2"])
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
        _ = try run(w, "herdr", options: ["hc": ""])
        XCTAssertNil(ConnectionSettingsStore(env: w.env).load().herdr.hc)
        XCTAssertNotNil(ConnectionSettingsStore(env: w.env).load().herdr.socket)
        _ = try run(w, "herdr", reset: true)
        XCTAssertEqual(ConnectionSettingsStore(env: w.env).load().herdr, .init())
        XCTAssertEqual(ConnectionSettingsStore(env: w.env).load().orca.profile, "p2")
    }

    func testBadChoicesAreRefusedAndNothingIsSaved() throws {
        let w = try world()
        let (code, out) = try run(w, "herdr", options: ["hc": "relative/hc"])
        XCTAssertEqual(code, 4)
        XCTAssertTrue(out.contains("absolute path"), out)
        let (code2, out2) = try run(w, "orca", options: ["profile": "../x"])
        XCTAssertEqual(code2, 4)
        XCTAssertTrue(out2.contains("not an Orca profile id"), out2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ConnectionSettingsStore(env: w.env).file.path))
        XCTAssertThrowsError(try run(w, "herdr", options: ["hc": "/x"], check: true))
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

    func testHerdrCheckListsSpacesTabsAndChatsWithTheirAccounts() throws {
        let w = try world()
        let work = try ProfileStore(env: w.env).create(displayName: "work")
        try RouteStore(env: w.env).set(folder: w.folder, profileId: work.id, knownProfileIDs: [work.id])

        let (code, text) = try run(w, "herdr", check: true)
        XCTAssertEqual(code, 0)
        XCTAssertTrue(text.hasPrefix("Herdr 0.1.23 is reachable: 2 spaces, 3 chats."), text)
        XCTAssertTrue(text.contains("  app  ~/src/app  → work"), text)
        XCTAssertTrue(text.contains("t1        Docs  [docs]  claude  idle  (can move to Orca)"), text)
        XCTAssertFalse(text.contains("private screen"))

        let (jsonCode, json) = try run(w, "herdr", check: true, json: true)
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

    func testHerdrUnreachableSaysWhy() throws {
        let w = try world(extra: ["HC_DOWN": "1"])
        let (code, text) = try run(w, "herdr", check: true)
        XCTAssertEqual(code, 1)
        XCTAssertTrue(text.hasPrefix("Herdr is not reachable: herdr-core did not answer"), text)
        XCTAssertTrue(text.contains("herdr-core is not running"), text)
        let (_, json) = try run(w, "herdr", check: true, json: true)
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

    func testOrcaCheckListsWorkspacesChatsAndBotsWithAccounts() throws {
        let w = try world()
        try orcaProfile(w, "p1", active: true)
        let work = try ProfileStore(env: w.env).create(displayName: "work")
        try RouteStore(env: w.env).set(folder: w.folder, profileId: work.id, knownProfileIDs: [work.id])

        let (code, json) = try run(w, "orca", check: true, json: true)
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

        let (_, text) = try run(w, "orca", check: true)
        XCTAssertTrue(text.hasPrefix("Orca 1.4.0 is reachable: 3 workspaces, 1 chat, 1 bot."), text)
        XCTAssertTrue(text.contains("  Profile:          p1 (found)"), text)
        XCTAssertTrue(text.contains("Reviewer  (claude, 3 chats)  Reviews PRs"), text)
        // Only read-only commands were run.
        XCTAssertTrue(w.orcaCalls.allSatisfy { ["status", "worktree", "repo", "agent", "bot"].contains($0[0]) && $0.contains("--json") })
        XCTAssertFalse(w.orcaCalls.contains { $0.starts(with: ["agent", "send"]) })
    }

    func testOrcaUnreachableSaysWhy() throws {
        let w = try world(extra: ["ORCA_DOWN": "1"])
        let (code, text) = try run(w, "orca", check: true)
        XCTAssertEqual(code, 1)
        XCTAssertTrue(text.hasPrefix("Orca is not reachable: Orca's runtime is not running"), text)
        try ConnectionSettingsStore(env: w.env).save(.init(orca: .init(profile: "gone")))
        let report = Connections(env: w.env).check(.orca)
        XCTAssertFalse(report.reachable)
        XCTAssertTrue(report.reason?.contains("profile gone has no state database") ?? false)
    }

    // MARK: Moving a Herdr chat into Orca

    func testMoveHerdrChatIntoOrca() throws {
        let w = try world()
        try w.screens([
            ["Do you trust the files in this folder?", "❯ 1. Yes, proceed"],
            ["This session belongs to another account.", "  1. Go back", "  2. Start new", "  3. Copy to work and continue"],
            ["> ", "  ⏵⏵ bypass permissions on (shift+tab to cycle)"],
        ])
        let chats = Chats(w)
        let (code, json) = try run(w, "move", "t1", json: true, chats: chats)
        XCTAssertEqual(code, 0, json)
        let record = try decode(ConnectionMoveRecord.self, json)
        XCTAssertEqual(record.status, .moved)
        XCTAssertEqual(record.orcaTerminal, "term-7")
        XCTAssertEqual(record.orcaWorkspace, "id:r1::\(w.folder)")
        XCTAssertEqual(record.space, "app")
        XCTAssertEqual(record.tab, "docs")
        XCTAssertEqual(record.title, "Docs")
        XCTAssertFalse(record.forced)

        // The Herdr chat was ended before Orca resumed it, and the resumed one was left running.
        XCTAssertEqual(chats.ended, [4000])
        let orca = w.orcaCalls.filter { $0[0] == "terminal" }
        let create = try XCTUnwrap(orca.first)
        XCTAssertEqual(Array(create.prefix(6)), ["terminal", "create", "--worktree", "id:r1::\(w.folder)", "--title", "Docs"])
        let shim = w.box.home.appendingPathComponent(".spillover/shims/claude").path
        XCTAssertEqual(
            create[7], "cd -- '\(w.folder)' && '\(shim)' --resume \(Self.conversation) --permission-mode 'bypassPermissions'")
        // Claude's questions were answered on the way: trust (Enter), account (down, down, Enter).
        let sends = orca.filter { $0[1] == "send" }.map { Array($0.dropFirst(4)) }
        XCTAssertEqual(sends, [["--enter", "--json"], ["--text", "\u{1B}[B", "--json"], ["--text", "\u{1B}[B", "--json"], ["--enter", "--json"]])
        XCTAssertFalse(orca.contains { $0[1] == "close" })

        // Then the Herdr tab was removed, last.
        let hc = w.hcCalls.map { $0.prefix(2).joined(separator: " ") }
        XCTAssertEqual(hc.suffix(2), ["kill t1", "rm t1"])
        // In order: look at the Herdr chat, open Orca's terminal, answer, and only then remove the tab.
        let steps = try String(contentsOf: w.box.root.appendingPathComponent("steps.log"), encoding: .utf8)
            .split(separator: "\n").map(String.init).filter { !$0.hasPrefix("orca status") && !$0.hasSuffix("list") && $0 != "orca terminal read" }
        XCTAssertEqual(steps, ["hc get --json", "orca terminal create", "orca terminal send", "orca terminal send", "orca terminal send", "orca terminal send", "hc kill t1", "hc rm t1"])

        // The record is kept for moving it back.
        let saved = ConnectionMoveStore(env: w.env).all()
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved[0].conversationId, Self.conversation)
        XCTAssertEqual(saved[0].herdrTerminal, "t1")
        XCTAssertEqual(saved[0].claudeOptions, ["--permission-mode", "bypassPermissions"])
        XCTAssertEqual(SafeFS.permissions(of: ConnectionMoveStore(env: w.env).file), 0o600)
        let (_, list) = try run(w, "moves")
        XCTAssertTrue(list.hasPrefix("moved: Docs (t1, app / docs) in ~/src/app → Orca terminal term-7"), list)
    }

    func testABusyChatIsNotMovedWithoutForce() throws {
        let w = try world()
        try herdrTerminal(w, "t1", status: "working")
        let chats = Chats(w)
        let (code, json) = try run(w, "move", "t1", json: true, chats: chats)
        XCTAssertEqual(code, 3)
        XCTAssertTrue(json.contains("\"outcome\" : \"busy\""), json)
        XCTAssertTrue(chats.ended.isEmpty)
        XCTAssertTrue(w.orcaCalls.allSatisfy { $0[0] != "terminal" })
        XCTAssertFalse(w.hcCalls.contains { $0[0] == "rm" || $0[0] == "kill" })
        XCTAssertTrue(ConnectionMoveStore(env: w.env).all().isEmpty)
    }

    func testForceMovesABusyChatAndTellsItToContinue() throws {
        let w = try world()
        try herdrTerminal(w, "t1", status: "working")
        try w.screens([["  ⏵⏵ bypass permissions on (shift+tab to cycle)"]])
        let chats = Chats(w)
        let (code, json) = try run(w, "move", "t1", force: true, json: true, chats: chats)
        XCTAssertEqual(code, 0, json)
        XCTAssertTrue(try decode(ConnectionMoveRecord.self, json).forced)
        let sends = w.orcaCalls.filter { $0.starts(with: ["terminal", "send"]) }
        XCTAssertEqual(sends.last?[5], ChatToOrca.continueMessage)
    }

    func testOtherTerminalsAreRefused() throws {
        let w = try world()
        try w.write(w.herdrDir, "t2.json", #"{"address":"t2","foreground":{"argv":["bash"]},"status":{"state":"idle"}}"#)
        XCTAssertEqual(try run(w, "move", "t2").0, 4)
        XCTAssertEqual(try run(w, "move", "t404").0, 4)
        XCTAssertThrowsError(try run(w, "move", nil))
        var down = w
        down.env.processEnv["ORCA_DOWN"] = "1"
        let (code, text) = try run(down, "move", "t1")
        XCTAssertEqual(code, 4)
        XCTAssertTrue(text.contains("start Orca first"), text)
        XCTAssertTrue(ConnectionMoveStore(env: w.env).all().isEmpty)
    }

    func testRollsBackWhenOrcaCannotResumeIt() throws {
        let w = try world(extra: ["ORCA_CREATE_FAIL": "1"])
        let chats = Chats(w)
        let (code, json) = try run(w, "move", "t1", json: true, chats: chats)
        XCTAssertEqual(code, 1)
        let record = try decode(ConnectionMoveRecord.self, json)
        XCTAssertEqual(record.status, .rolledBack)
        XCTAssertTrue(record.reason?.contains("Orca did not open a terminal") ?? false, record.reason ?? "")
        // The chat was resumed in its own Herdr terminal, which was kept.
        let shim = w.box.home.appendingPathComponent(".spillover/shims/claude").path
        XCTAssertEqual(
            w.hcCalls.last, ["send", "t1", "cd -- '\(w.folder)' && '\(shim)' --resume \(Self.conversation)"])
        XCTAssertFalse(w.hcCalls.contains { $0[0] == "rm" || $0[0] == "kill" })
        XCTAssertEqual(ConnectionMoveStore(env: w.env).all().map(\.status), [.rolledBack])
    }

    func testRollsBackWhenClaudeNeverGetsReadyInOrca() throws {
        let w = try world()
        try w.screens([["Loading…"]])
        let chats = Chats(w)
        let (code, json) = try run(w, "move", "t1", json: true, chats: chats)
        XCTAssertEqual(code, 1)
        XCTAssertEqual(try decode(ConnectionMoveRecord.self, json).status, .rolledBack)
        // The copy started in Orca was ended and its terminal closed before Herdr resumed it.
        XCTAssertEqual(chats.ended, [4000, 5000])
        XCTAssertEqual(w.orcaCalls.last, ["terminal", "close", "--terminal", "term-7", "--json"])
        XCTAssertEqual(w.hcCalls.last?.first, "send")
        XCTAssertFalse(w.hcCalls.contains { $0[0] == "rm" })
    }

    func testRollsBackWhenTheHerdrTabCannotBeRemoved() throws {
        let w = try world(extra: ["HC_RM_FAIL": "1"])
        try w.screens([["  ⏵⏵ bypass permissions on (shift+tab to cycle)"]])
        let chats = Chats(w)
        let (code, json) = try run(w, "move", "t1", json: true, chats: chats)
        XCTAssertEqual(code, 1)
        let record = try decode(ConnectionMoveRecord.self, json)
        XCTAssertEqual(record.status, .rolledBack)
        XCTAssertTrue(record.reason?.contains("did not remove the old tab") ?? false)
        XCTAssertEqual(chats.ended, [4000, 5000])
        XCTAssertTrue(w.orcaCalls.contains(["terminal", "close", "--terminal", "term-7", "--json"]))
        // Resumed in Herdr again, after the Orca copy was ended.
        XCTAssertEqual(w.hcCalls.last?.first, "send")
    }

    // MARK: Pure rules

    func testClaudeScreenAnswers() {
        XCTAssertEqual(ClaudeScreenAnswers.answer("Do you trust the files in this folder?"), [.enter])
        XCTAssertEqual(ClaudeScreenAnswers.answer("This session belongs to another account\n3. Copy to work"), [.down, .down, .enter])
        XCTAssertEqual(ClaudeScreenAnswers.answer("Copy this session to Acme?\n Go Back"), [.up, .enter])
        XCTAssertEqual(ClaudeScreenAnswers.answer("Make auto mode your default?"), [.down, .enter])
        // A plugin is never installed for the person: declined.
        XCTAssertEqual(ClaudeScreenAnswers.answer("Install this LSP plugin?\n❯ 1. Yes\n  2. No"), [.escape])
        XCTAssertEqual(ClaudeScreenAnswers.sequence(.escape), "\u{1B}")
        // Prompt text further up the screen (the conversation, a quote) is not answered.
        let scrolled = (["Do you trust the files in this folder?"] + Array(repeating: "earlier output", count: 12) + ["? for shortcuts"])
            .joined(separator: "\n")
        XCTAssertNil(ClaudeScreenAnswers.answer(scrolled))
        XCTAssertTrue(ClaudeScreenAnswers.isReady(scrolled))
        XCTAssertNil(ClaudeScreenAnswers.answer("? for shortcuts"))
        XCTAssertTrue(ClaudeScreenAnswers.isReady("> \n ? for shortcuts"))
        XCTAssertTrue(ClaudeScreenAnswers.isReady("⏵⏵ Accept edits on"))
        XCTAssertFalse(ClaudeScreenAnswers.isReady("Do you trust this folder? (shift+tab to cycle)"))
        XCTAssertFalse(ClaudeScreenAnswers.isReady("bypass permissions on · enter to confirm"))
        XCTAssertFalse(ClaudeScreenAnswers.isReady("Loading"))
    }

    func testCommandAndWorkspaceRules() {
        let id = Self.conversation
        XCTAssertEqual(
            ChatToOrca.command(claude: "/h/claude", cwd: "/w/app", conversationId: id, options: ["--model", "opus[1m]", "--dangerously-skip-permissions"]),
            "cd -- '/w/app' && '/h/claude' --resume \(id) --model 'opus[1m]' --dangerously-skip-permissions")
        XCTAssertNil(ChatToOrca.command(claude: "/h/claude", cwd: "/w/it's", conversationId: id, options: []))
        XCTAssertNil(ChatToOrca.command(claude: "/h/claude", cwd: "/w/app", conversationId: "not-an-id", options: []))
        let ws = [
            Orca.Workspace(id: "r::/w", repoId: "r", name: "w", path: "/w", branch: nil),
            Orca.Workspace(id: "r::/w/app", repoId: "r", name: "app", path: "/w/app", branch: nil),
        ]
        XCTAssertEqual(ChatToOrca.workspace(for: "/w/app", in: ws), "id:r::/w/app")
        XCTAssertEqual(ChatToOrca.workspace(for: "/w/app/sub", in: ws), "id:r::/w/app")
        XCTAssertEqual(ChatToOrca.workspace(for: "/w/apple", in: ws), "id:r::/w")
        XCTAssertEqual(ChatToOrca.workspace(for: "/x", in: ws), "path:/x")
    }

    func testHerdrTerminalParsing() {
        let list = Herdr.parseTerminals(#"""
            {"terminals":[{"address":"t1","state":"running","cwd":"/a","labels":{"herdr.space":"s","herdr.tab":"tab","where":"S / 1 · Docs"},
              "foreground":{"argv":["/x/claude","--session-id","11111111-2222-4333-8444-555555555555"],"cwd":"/a/b","pid":7},"status":{"state":"done"}},
             {"id":"t2","argv":["bash"]},{"state":"running"}]}
            """#)
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].cwd, "/a/b")
        XCTAssertEqual(list[0].title, "Docs")
        XCTAssertEqual(list[0].conversationId, Self.conversation)
        XCTAssertTrue(list[0].isClaude && list[0].isIdle)
        XCTAssertEqual(list[0].pid, 7)
        XCTAssertEqual(list[1].title, "t2")
        XCTAssertFalse(list[1].isClaude)
        XCTAssertTrue(Herdr.parseTerminals("not json").isEmpty)
    }
}
