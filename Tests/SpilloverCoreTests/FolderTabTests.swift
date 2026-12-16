import Foundation
import XCTest

@testable import SpilloverCore

/// The Orca bots and Herdr spaces tabs of "Folders & bots": which rows have a folder, what is shown
/// when, and exactly which commands run. Fake `hc` and `orca-ide` in a home of their own.
final class FolderTabTests: XCTestCase {
    private var box: Sandbox!
    private var env: SBEnvironment!
    private var log: URL { box.root.appendingPathComponent("calls.log") }
    private var calls: [String] { box.read(log).split(separator: "\n").map(String.init) }

    override func setUpWithError() throws {
        box = try Sandbox()
        // Each logs its arguments and prints the file for them; without one it fails.
        for tool in ["hc", "orca-ide"] {
            try box.write("tools/\(tool)", """
                #!/bin/sh
                echo "\(tool) $*" >> "$CALLS"
                cat "$ANSWERS/\(tool)-$1.json" 2>/dev/null && exit 0
                echo "not running" >&2; exit 1
                """, mode: 0o755)
        }
        env = box.env
        env.processEnv = [
            "PATH": box.home.appendingPathComponent("tools").path + ":/usr/bin:/bin", "CALLS": log.path,
            "ANSWERS": try box.mkdir("answers").path,
        ]
        try box.write("answers/orca-ide-status.json", #"{"result":{"runtime":{"reachable":true}}}"#)
        try box.write("answers/hc-server.json", #"{"version":"1"}"#)
        try box.write("answers/hc-ls.json", #"{"terminals":[]}"#)
        try bots(#"{"id":"b1","name":"Reviewer","specialty":"Reviews changes"}"#)
    }

    private func bots(_ list: String) throws { try box.write("answers/orca-ide-bot.json", #"{"ok":true,"result":{"bots":[\#(list)]}}"#) }

    @discardableResult
    private func botFolder(_ folder: String, id: String) throws -> String {
        try box.write(".orca/bots/\(folder)/bot.json", #"{"id":"\#(id)","name":"x"}"#)
        return box.home.appendingPathComponent(".orca/bots/\(folder)").path
    }

    private func rows(_ tool: ConnectionReport.Tool) throws -> [FolderTab.Row] {
        try XCTUnwrap(Connections(env: env).tab(tool, on: true).groups).flatMap(\.rows)
    }

    private func terminal(_ id: String, _ space: String?, _ cwd: String?) -> String {
        let labels = space.map { #""herdr.space":"\#($0)""# } ?? ""
        return #"{"address":"\#(id)","state":"running","labels":{\#(labels)}\#(cwd.map { #","cwd":"\#($0)""# } ?? "")}"#
    }

    private func terminals(_ list: [String]) throws { try box.write("answers/hc-ls.json", "{\"terminals\":[\(list.joined(separator: ","))]}") }

    // MARK: Commands

    func testOffAsksOnlyWhetherTheToolIsSetUp() {
        let orca = Connections(env: env).tab(.orca, on: false)
        XCTAssertEqual(orca, FolderTab(tool: .orca, setUp: true))
        XCTAssertEqual(Connections(env: env).tab(.herdr, on: false), FolderTab(tool: .herdr, setUp: true))
        XCTAssertEqual(calls, ["orca-ide status --json", "hc server status --json"])
    }

    func testOnRunsOnlyTheList() {
        XCTAssertNotNil(Connections(env: env).tab(.orca, on: true).groups)
        XCTAssertNotNil(Connections(env: env).tab(.herdr, on: true).groups)
        XCTAssertEqual(calls, ["orca-ide bot list --json", "hc ls --json"])
    }

    func testAToolThatIsNotThereRunsNothing() {
        // Nowhere near the tools, and not where a real one may be installed on this computer.
        env.processEnv["PATH"] = "/usr/bin:/bin"
        XCTAssertNoThrow(try ConnectionSettingsStore(env: env).save(.init(orca: .init(cli: box.root.path + "/gone"))))
        for tool in ConnectionReport.Tool.allCases {
            for on in [true, false] {
                let tab = Connections(env: env).tab(tool, on: on)
                XCTAssertFalse(tab.setUp)
                XCTAssertNotNil(tab.reason)
                XCTAssertNil(tab.groups)
            }
        }
        XCTAssertEqual(calls, [])
    }

    func testAToolThatDoesNotAnswerIsNotSetUp() throws {
        try FileManager.default.removeItem(at: box.home.appendingPathComponent("answers"))
        for tool in ConnectionReport.Tool.allCases {
            for on in [true, false] {
                let tab = Connections(env: env).tab(tool, on: on)
                XCTAssertFalse(tab.setUp)
                XCTAssertTrue(tab.reason?.contains("installed but not answering") ?? false, tab.reason ?? "")
            }
        }
        XCTAssertEqual(calls.count, 4)
    }

    /// An answer that is no list is not an empty list.
    func testAnAnswerWithoutAListIsNotSetUp() throws {
        try box.write("answers/orca-ide-bot.json", #"{"ok":false}"#)
        try box.write("answers/hc-ls.json", "hello")
        XCTAssertFalse(Connections(env: env).tab(.orca, on: true).setUp)
        XCTAssertFalse(Connections(env: env).tab(.herdr, on: true).setUp)
    }

    /// The refresh timer's state, and changing a row's account or model.
    func testTheStateAndSettingARowRunNoCommand() throws {
        let folder = try botFolder("reviewer", id: "b1")
        let work = try ProfileStore(env: env).create(displayName: "Work")
        try RouteStore(env: env).set(folder: folder, profileId: work.id, knownProfileIDs: [work.id])
        try FolderModels(env: env).set(folder: folder, to: .claude(.haiku))
        let listed = StateReport.build(env: env, sessions: []).folders.first { $0.path == folder }
        XCTAssertEqual(listed?.exact, work.id)
        XCTAssertEqual(listed?.runsOn.setting, "haiku")
        try FolderModels(env: env).reset(folder: folder)
        try RouteStore(env: env).remove(folder: folder)
        // Nothing is set on it any more: the state has it only because it was asked to.
        XCTAssertFalse(StateReport.build(env: env, sessions: []).folders.contains { $0.path == folder })
        let asked = StateReport.build(env: env, sessions: [], also: [folder]).folders.first { $0.path == folder }
        XCTAssertEqual(asked?.assigned, false)
        XCTAssertEqual(asked?.recent, false)
        XCTAssertEqual(calls, [])
    }

    func testTheCommandLine() async throws {
        try botFolder("reviewer", id: "b1")
        func run(_ tab: String, options: [String: String] = [:], json: Bool = true) async throws -> (Int32, String) {
            var lines: [String] = []
            let code = try await ConnectCommand.run(
                verb: "orca", target: nil, options: options, reset: false, check: false, force: false, json: json, tab: tab,
                connections: Connections(env: env), mover: { ChatToOrca(env: self.env) }, moves: ConnectionMoveStore(env: env),
                home: box.home.path, line: { lines.append($0) })
            return (code, lines.joined(separator: "\n"))
        }
        let (code, json) = try await run("on")
        XCTAssertEqual(code, 0)
        XCTAssertEqual(try JSONDecoder().decode(FolderTab.self, from: Data(json.utf8)).groups?.first?.rows.first?.name, "Reviewer")
        XCTAssertFalse(json.contains("Reviews changes"))
        let (_, text) = try await run("on", json: false)
        XCTAssertEqual(text, "  Reviewer  ~/.orca/bots/reviewer")
        for (tab, options) in [("maybe", [:]), ("on", ["cli": "/x"])] {
            do { _ = try await run(tab, options: options); XCTFail("expected a usage error") } catch is ConnectCommand.UsageError {}
        }
        try FileManager.default.removeItem(at: box.home.appendingPathComponent("answers"))
        let (failed, _) = try await run("off")
        XCTAssertEqual(failed, 1)
    }

    // MARK: Rows

    func testABotHasAFolderOnlyOnAnExactIdMatch() throws {
        // The folder's name says nothing: only the id in its bot.json does.
        let renamed = try botFolder("old-name", id: "b1")
        try botFolder("namesake", id: "other")
        try botFolder("copy-1", id: "b3")
        try botFolder("copy-2", id: "b3")
        try box.write(".orca/bots/broken/bot.json", "{")
        try box.mkdir(".orca/bots/empty")
        try bots(#"{"id":"b1","name":"Reviewer"},{"id":"b2","name":"namesake"},{"id":"b3","name":"Copied"}"#)
        let rows = try rows(.orca)
        XCTAssertEqual(rows.map(\.name), ["Reviewer", "namesake", "Copied"])
        XCTAssertEqual(rows.map(\.folder), [renamed, nil, nil])
        XCTAssertNil(rows[0].note)
        XCTAssertNotNil(rows[1].note)
        XCTAssertNotNil(rows[2].note)
    }

    func testBotsOnOtherComputersAreGroupedWithoutAFolder() throws {
        // Even when a bot here has the same id.
        try botFolder("reviewer", id: "b1")
        try bots([
            #"{"id":"b1","name":"Here","server":null}"#, #"{"id":"b1","name":"R1","server":{"name":"studio","on":true}}"#,
            #"{"id":"c","name":"R2","server":{"name":"  ","on":false}}"#, #"{"id":"d","name":"R3","server":{}}"#,
            #"{"id":"e","name":"R4","server":"odd"}"#, #"{"id":"f","name":"R5","server":false}"#,
            #"{"id":"g","name":"R6","server":{"name":7}}"#, #"{"id":"h","name":"R7","server":{"name":"studio"}}"#,
        ].joined(separator: ","))
        let groups = try XCTUnwrap(Connections(env: env).tab(.orca, on: true).groups)
        XCTAssertEqual(groups.map(\.title), [nil, "On studio", "On another computer"])
        XCTAssertEqual(groups.map { $0.rows.map(\.name) }, [["Here"], ["R1", "R7"], ["R2", "R3", "R4", "R5", "R6"]])
        XCTAssertNil(groups[0].note)
        XCTAssertTrue(groups.dropFirst().allSatisfy { $0.note != nil && $0.rows.allSatisfy { $0.folder == nil } })
        XCTAssertNotNil(groups[0].rows[0].folder)
    }

    func testASpaceHasAFolderOnlyWhenAllItsTerminalsShareIt() throws {
        let app = try box.mkdir("src/app").path, docs = try box.mkdir("src/docs").path
        try terminals([
            terminal("t1", "app", app), terminal("t2", "app", app + "/"), terminal("t3", "app", nil),
            terminal("t4", "both", app), terminal("t5", "both", app), terminal("t6", "both", docs),
            terminal("t7", "bare", nil), terminal("t8", nil, app),
        ])
        let rows = try rows(.herdr)
        XCTAssertEqual(rows.map(\.name), ["app", "both", "bare", "Other"])
        XCTAssertEqual(rows.map(\.folder), [app, nil, nil, nil])
        XCTAssertEqual(rows.map { $0.note == nil }, [true, false, false, false])
        XCTAssertTrue(rows[1].note?.contains("more than one folder") ?? false)
    }

    func testTheOpsBotsFolderIsMarkedSoItsMenuOffersNoTier() throws {
        let ops = try botFolder("ops", id: "o"), other = try botFolder("reviewer", id: "b1")
        try OpsBot(env: env).set(name: "Ops", key: "k", folder: ops)
        let models = FolderModels(env: env)
        XCTAssertTrue(models.report(for: ops).opsBot)
        XCTAssertFalse(models.report(for: other).opsBot)
        let tiers = [FolderModels.Option(id: "haiku", title: "Claude Haiku", warning: nil), .init(id: "tier:quick", title: "Quick tier", warning: "w")]
        XCTAssertEqual(FolderModels.offered(tiers, for: models.report(for: ops)).map(\.id), ["haiku"])
        XCTAssertEqual(FolderModels.offered(tiers, for: models.report(for: other)).map(\.id), ["haiku", "tier:quick"])
    }

    func testALongListStartsWithTheFirstFew() {
        func group(_ title: String?, _ n: Int) -> FolderTab.Group {
            .init(title: title, note: nil, rows: (0..<n).map { .init(name: "\($0)", folder: nil) })
        }
        let groups = [group(nil, 5), group("On a", 5), group("On b", 2)]
        XCTAssertEqual(FolderTab.count(groups), 12)
        XCTAssertEqual(FolderTab.first(8, of: groups).map(\.rows.count), [5, 3])
        XCTAssertEqual(FolderTab.first(8, of: [group(nil, 8)]), [group(nil, 8)])
    }

    // MARK: What is shown

    func testWhatATabShows() {
        let groups = [FolderTab.Group(title: nil, note: nil, rows: [.init(name: "Reviewer", folder: nil)])]
        func shown(_ answer: FolderTab?, on: Bool) -> FolderTabState.Shown {
            var s = FolderTabState()
            let n = s.ask()
            if let answer { s.take(answer, asked: n) }
            return s.shown(on: on)
        }
        XCTAssertEqual(shown(nil, on: false), .checking)
        XCTAssertEqual(shown(nil, on: true), .checking)
        let gone = FolderTab(tool: .orca, setUp: false, reason: "why")
        XCTAssertEqual(shown(gone, on: false), .setUpFirst(reason: "why"))
        XCTAssertEqual(shown(gone, on: true), .setUpFirst(reason: "why"))
        XCTAssertEqual(shown(FolderTab(tool: .orca, setUp: true), on: false), .off)
        XCTAssertEqual(shown(FolderTab(tool: .orca, setUp: true), on: true), .loading)
        XCTAssertEqual(shown(FolderTab(tool: .orca, setUp: true, groups: groups), on: true), .rows(groups))
        XCTAssertEqual(shown(FolderTab(tool: .orca, setUp: true, groups: groups), on: false), .off)
    }

    func testLateAnswersAreDropped() {
        var s = FolderTabState()
        let left = s.ask()
        s.drop()
        XCTAssertFalse(s.take(FolderTab(tool: .orca, setUp: true), asked: left))
        XCTAssertNil(s.answer)
        XCTAssertFalse(s.waiting)
        // Asked again before the first answer came: only the newer one counts.
        let first = s.ask(), second = s.ask()
        XCTAssertFalse(s.take(FolderTab(tool: .orca, setUp: false), asked: first))
        XCTAssertTrue(s.waiting)
        XCTAssertTrue(s.take(FolderTab(tool: .orca, setUp: true), asked: second))
        XCTAssertEqual(s.shown(on: false), .off)
        // Switched off while the list was on its way: the tab stays as it was.
        let list = s.ask()
        s.drop()
        s.take(FolderTab(tool: .orca, setUp: true, groups: []), asked: list)
        XCTAssertEqual(s.shown(on: false), .off)
        XCTAssertNil(s.answer?.groups)
    }
}
