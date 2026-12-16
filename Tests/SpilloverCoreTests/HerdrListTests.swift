import Foundation
import XCTest

@testable import SpilloverCore

/// Listing Herdr's terminals when `hc ls --json` gives short rows (hc 0.1.23): where the details
/// come from, what is left out and what is said to be unknown. A fake `hc` in a home of its own.
final class HerdrListTests: XCTestCase {
    private static let chat = "11111111-2222-4333-8444-555555555555"
    private var box: Sandbox!
    private var env: SBEnvironment!
    private var log: URL { box.root.appendingPathComponent("calls.log") }
    private var calls: [String] { box.read(log).split(separator: "\n").map(String.init) }

    override func setUpWithError() throws {
        box = try Sandbox()
        // `ls` and `connect` print their file (`connect` keeps what it was sent); `get` prints the
        // terminal's, or fails with its `.err`, or says as hc does that there is none.
        try box.write("tools/hc", """
            #!/bin/sh
            echo "$*" >> "$CALLS"
            case "$1" in
              server) echo '{"version":"0.1.23"}' ;;
              connect) cat > "$ANSWERS/sent"; cat "$ANSWERS/connect" 2>/dev/null || { echo "no connect" >&2; exit 2; } ;;
              ls) cat "$ANSWERS/ls" ;;
              get) if [ -f "$ANSWERS/$3.err" ]; then cat "$ANSWERS/$3.err" >&2; exit 1; fi
                   cat "$ANSWERS/$3" 2>/dev/null && exit 0
                   echo '{"error":{"kind":"not_found","message":"no terminal"}}' >&2; exit 3 ;;
            esac
            """, mode: 0o755)
        env = box.env
        env.processEnv = [
            "PATH": box.home.appendingPathComponent("tools").path + ":/usr/bin:/bin", "CALLS": log.path,
            "ANSWERS": try box.mkdir("answers").path,
        ]
    }

    private func answer(_ name: String, _ text: String) throws { try box.write("answers/\(name)", text) }

    private func short(_ ids: String...) throws {
        let rows = ids.map { #"{"address":"\#($0)","agent":"claude","name":"n-\#($0)","cwd":"/shell","state":"live","turn":0}"# }
        try answer("ls", #"{"hidden_finished":0,"terminals":[\#(rows.joined(separator: ","))]}"#)
    }

    private func full(_ id: String, space: String? = "garden", cwd: String = "/garden", state: String = "live") -> String {
        let labels = space.map { #""herdr.space":"\#($0)""# } ?? ""
        return #"{"address":"\#(id)","argv":["bash"],"cwd":"/shell","labels":{\#(labels)},"state":"\#(state)","status":{"state":"idle"},"#
            + #""foreground":{"argv":["claude","--resume","\#(Self.chat)"],"cwd":"\#(cwd)","pid":7}}"#
    }

    private func spaces() -> [ConnectionReport.Space] { Connections(env: env).checkHerdr().spaces }
    private func rows() throws -> [FolderTab.Row] { try XCTUnwrap(Connections(env: env).tab(.herdr, on: true).groups).flatMap(\.rows) }

    func testFullRowsMakeOneCall() throws {
        try answer("ls", #"{"terminals":[\#(full("t1")),{"address":"t2","state":"live","labels":{}}]}"#)
        XCTAssertEqual(try Herdr(env: env).terminals().map(\.space), ["garden", nil])
        XCTAssertEqual(calls, ["ls --json"])
    }

    func testNoTerminalsMakeOneCall() throws {
        try short()
        XCTAssertEqual(try Herdr(env: env).terminals(), [])
        XCTAssertEqual(calls, ["ls --json"])
    }

    func testShortRowsAreReadWithOneMoreCall() throws {
        try short("t1", "t2", "t3")
        try answer("connect", #"{"id":1,"jsonrpc":"2.0","result":{"hidden_finished":0,"machines":[],"terminals":[\#(full("t1")),\#(full("t2"))]}}"# + "\n")
        let list = try Herdr(env: env).terminals()
        XCTAssertEqual(list.map(\.address), ["t1", "t2"])
        XCTAssertTrue(list.allSatisfy { $0.isClaude && $0.isIdle && $0.space == "garden" && $0.cwd == "/garden" })
        XCTAssertEqual(calls, ["ls --json", "connect"])
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(box.read(box.home.appendingPathComponent("answers/sent")).utf8)) as? [String: Any])
        XCTAssertEqual(sent["method"] as? String, "terminal.list")
    }

    func testEveryCallerGetsTheDetails() throws {
        try short("t1", "t2")
        for id in ["t1", "t2"] { try answer(id, full(id)) }
        XCTAssertEqual(try rows().map(\.name), ["garden"])
        XCTAssertEqual(try rows().first?.folder, "/garden")
        XCTAssertEqual(spaces().map(\.name), ["garden"])
        XCTAssertEqual(spaces().first?.chats.map(\.movable), [true, true])
        XCTAssertEqual(spaces().first?.chats.first?.conversationId, Self.chat)
    }

    /// An hc whose `connect` answers with an error, or with rows as short as `ls`, is asked per terminal.
    func testWithoutAUsableListEachTerminalIsRead() throws {
        try short("t1")
        try answer("t1", full("t1"))
        for reply in [#"{"id":1,"error":{"code":-32601,"message":"unknown method"}}"#, #"{"id":1,"result":{"terminals":[{"address":"t1"}]}}"#, "hello"] {
            try answer("connect", reply)
            XCTAssertEqual(try Herdr(env: env).terminals().map(\.space), ["garden"], reply)
        }
        XCTAssertEqual(Array(calls.prefix(3)), ["ls --json", "connect", "get --json t1"])
    }

    func testATerminalThatEndsBetweenTheCallsIsLeftOut() throws {
        try short("gone", "ended", "t3")
        try answer("ended", full("ended", state: "finished"))
        try answer("t3", full("t3"))
        XCTAssertEqual(try Herdr(env: env).terminals().map(\.address), ["t3"])
    }

    func testAFailingGetHidesNothingAndInventsNothing() throws {
        try short("t1", "t2", "t3")
        try answer("t1", full("t1"))
        try answer("t2.err", "the core is busy")
        try answer("t3", "not json")
        let list = try Herdr(env: env).terminals()
        XCTAssertEqual(list.map(\.address), ["t1", "t2", "t3"])
        XCTAssertEqual(list.map(\.unread), [false, true, true])
        XCTAssertEqual(list.map(\.cwd), ["/garden", nil, nil])
        XCTAssertEqual(list.map(\.space), ["garden", nil, nil])
        XCTAssertEqual(list[1].title, "n-t2")
        // Not "Other", which says that they are in no space.
        XCTAssertEqual(try rows().map(\.name), ["garden", "Unknown"])
        XCTAssertEqual(try rows().map(\.folder), ["/garden", nil])
        XCTAssertNotNil(try rows().last?.note)
        XCTAssertEqual(spaces().map(\.name), ["garden", "Unknown"])
        XCTAssertNil(spaces().last?.folder)
        XCTAssertEqual(spaces().last?.chats.map(\.movable), [false, false])
    }
}
