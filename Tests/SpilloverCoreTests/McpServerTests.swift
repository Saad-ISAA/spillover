import Foundation
import XCTest

@testable import SpilloverCore

/// `spillover mcp-server`: the protocol, each read tool against made-up homes, each act tool
/// against the core function its CLI command uses, the act guard, installing the read-only
/// server. Nothing outside the test home is read.
final class McpServerTests: XCTestCase {
    // MARK: Helpers

    private func call(_ server: McpServer, _ method: String, _ params: [String: Any]? = nil, id: Int = 1) async throws -> [String: Any] {
        var message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { message["params"] = params }
        let line = String(decoding: try JSONSerialization.data(withJSONObject: message), as: UTF8.self)
        let answer = await server.handle(line)
        let reply = try XCTUnwrap(answer)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
    }

    /// A tool's answer as JSON (fails the test on a protocol error or a tool error).
    private func tool(_ server: McpServer, _ name: String, _ arguments: [String: Any] = [:]) async throws -> (json: [String: Any], text: String) {
        let reply = try await call(server, "tools/call", ["name": name, "arguments": arguments])
        let result = try XCTUnwrap(reply["result"] as? [String: Any], "\(reply)")
        let text = try XCTUnwrap(((result["content"] as? [[String: Any]])?.first)?["text"] as? String)
        XCTAssertEqual(result["isError"] as? Bool, false, text)
        let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        return (json, text)
    }

    private func errorMessage(_ reply: [String: Any]) -> (code: Int, message: String)? {
        guard let e = reply["error"] as? [String: Any] else { return nil }
        return ((e["code"] as? NSNumber)?.intValue ?? 0, e["message"] as? String ?? "")
    }

    private func tools(
        _ box: Sandbox, _ mode: SpilloverMcpTools.Mode = .readOnly, folder: String? = nil, bots: [String] = [],
        now: @escaping () -> Date = Date.init, zone: String = "Asia/Riyadh", runner: CommandRunning = FakeRunner()
    ) -> McpServer {
        SpilloverMcpTools(
            env: box.env, mode: mode, callerFolder: folder ?? box.home.path, now: now, botNames: { bots }, zone: TimeZone(identifier: zone)!,
            computer: { Computer(name: "desk-pc", system: "Linux", version: "Ubuntu 26.04 LTS") }, runner: runner
        ).server(version: "test")
    }

    private func snapshot(_ id: String, five: Double, seven: Double, now: Date = Date()) -> UsageSnapshot {
        UsageSnapshot(profileId: id, capturedAt: now, windows: [
            .init(kind: .fiveHour, usedPercentage: five, resetsAt: now.addingTimeInterval(2 * 3600)),
            .init(kind: .sevenDay, usedPercentage: seven, resetsAt: now.addingTimeInterval(3 * 86400)),
        ])
    }

    // MARK: Protocol

    func testInitializeListsAndAnswersInBothModes() async throws {
        let box = try Sandbox()
        let read = tools(box)
        let hello = try await call(read, "initialize", ["protocolVersion": "2025-03-26", "capabilities": [:]])
        let result = try XCTUnwrap(hello["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-03-26")
        XCTAssertEqual((result["serverInfo"] as? [String: Any])?["name"] as? String, "spillover")
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
        // An unknown version gets the newest one this server speaks.
        let other = try await call(read, "initialize", ["protocolVersion": "1999-01-01"])
        XCTAssertEqual((other["result"] as? [String: Any])?["protocolVersion"] as? String, McpServer.protocolVersions[0])

        let readTools = ["where_am_i", "usage", "limit_forecast", "moves_timeline", "delegates_status", "delegate_spend"]
        let listed = try await call(read, "tools/list")
        let names = ((listed["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        XCTAssertEqual(names, readTools)
        for t in (listed["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? [] {
            XCTAssertEqual((t["inputSchema"] as? [String: Any])?["type"] as? String, "object")
            XCTAssertFalse((t["description"] as? String ?? "").isEmpty)
        }
        let act = tools(box, .act)
        let actListed = try await call(act, "tools/list")
        let actNames = ((actListed["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        XCTAssertEqual(actNames, readTools + ["move_chat", "move_chat_to_orca", "set_folder_account", "pause_delegates", "switch_mcp_server"])
        // No tool signs in, removes an account, or handles keys or secrets.
        for name in actNames ?? [] {
            for word in ["login", "sign", "remove", "key", "secret", "token", "logout"] { XCTAssertFalse(name.contains(word), name) }
        }
        // Act tools are not there to call in read-only mode.
        let refused = try await call(read, "tools/call", ["name": "pause_delegates", "arguments": ["action": "pause"]])
        XCTAssertEqual(errorMessage(refused)?.code, -32602)
        XCTAssertFalse(Delegates(env: box.env).isPaused)
    }

    func testBadInputGetsJSONRPCErrors() async throws {
        let box = try Sandbox()
        let server = tools(box)
        let parse = await server.handle("{not json")
        XCTAssertTrue(parse?.contains("-32700") == true)
        let notObject = await server.handle("[1,2]")
        XCTAssertTrue(notObject?.contains("-32600") == true)
        let notification = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertNil(notification)
        let blank = await server.handle("   ")
        XCTAssertNil(blank)
        let noMethod = try await call(server, "resources/list")
        XCTAssertEqual(errorMessage(noMethod)?.code, -32601)
        let noTool = try await call(server, "tools/call", ["name": "nope"])
        XCTAssertEqual(errorMessage(noTool)?.code, -32602)
        let noName = try await call(server, "tools/call", [:])
        XCTAssertEqual(errorMessage(noName)?.code, -32602)
        let listArgs = try await call(server, "tools/call", ["name": "usage", "arguments": [1]])
        XCTAssertEqual(errorMessage(listArgs)?.code, -32602)
        let wrongType = try await call(server, "tools/call", ["name": "usage", "arguments": ["days": "seven"]])
        XCTAssertEqual(errorMessage(wrongType)?.message, "Invalid params: days must be a whole number")
        let outOfRange = try await call(server, "tools/call", ["name": "moves_timeline", "arguments": ["limit": 0]])
        XCTAssertEqual(errorMessage(outOfRange)?.message, "Invalid params: limit must be from 1 to 500")
        let unknown = try await call(server, "tools/call", ["name": "limit_forecast", "arguments": ["extra": true]])
        XCTAssertEqual(errorMessage(unknown)?.message, "Invalid params: unknown argument: extra")
        let boolNotNumber = try await call(server, "tools/call", ["name": "usage", "arguments": ["days": true]])
        XCTAssertEqual(errorMessage(boolNotNumber)?.code, -32602)
        let relative = try await call(server, "tools/call", ["name": "where_am_i", "arguments": ["folder": "here"]])
        XCTAssertEqual(errorMessage(relative)?.message, "Invalid params: folder must be an absolute path")
        // An id is echoed back, whatever its type.
        let echoed = await server.handle(#"{"jsonrpc":"2.0","id":"abc","method":"ping"}"#)
        XCTAssertTrue(echoed?.contains(#""id":"abc""#) == true)
    }

    func testServeAnswersEachLineInOrder() async throws {
        let box = try Sandbox()
        var input = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
        ]
        var out: [String] = []
        await tools(box).serve(readLine: { input.isEmpty ? nil : input.removeFirst() }, write: { out.append($0) })
        XCTAssertEqual(out.count, 2)
        XCTAssertTrue(out[0].contains(#""id":1"#) && out[0].contains("protocolVersion"))
        XCTAssertTrue(out[1].contains(#""id":2"#) && out[1].contains("where_am_i"))
    }

    // MARK: Read tools

    /// The folder a chat's tools answer for, when its environment says `PWD` is `pwd`.
    private func callerFolder(pwd: String?) throws -> String {
        let box = try Sandbox(processEnv: pwd.map { ["PWD": $0] } ?? [:])
        return SpilloverMcpTools(env: box.env, mode: .readOnly, botNames: { [] }).callerFolder
    }

    func testTheCallersFolderIsTheRealWorkingFolderWhateverPWDSays() throws {
        let box = try Sandbox()
        let real = FileManager.default.currentDirectoryPath
        XCTAssertEqual(try callerFolder(pwd: box.home.path), real, "another folder that exists")
        XCTAssertEqual(try callerFolder(pwd: box.home.path + "/gone"), real, "a folder that does not exist")
        for pwd in [nil, "", ".", "code/app"] { XCTAssertEqual(try callerFolder(pwd: pwd), real, pwd ?? "no PWD") }
        // A link to the working folder is that folder under the name the user knows it by.
        let link = box.home.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        XCTAssertEqual(try callerFolder(pwd: link), link)
    }

    /// The built `spillover`, next to the test bundle.
    private var builtSpillover: URL {
        #if os(macOS)
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        #else
        let products = Bundle.main.bundleURL
        #endif
        return products.appendingPathComponent("spillover")
    }

    /// Orca starts a bot's chat in the bot's folder but leaves PWD at its own server folder, and
    /// the chat's MCP servers get both.
    func testTheServerStartedWithAnotherFoldersPWDAnswersForItsWorkingFolder() throws {
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let work = try service.profiles.create(displayName: "Work")
        let bot = try box.mkdir("bots/helper")
        let host = try box.mkdir("host/server")
        try service.assign(folder: bot.path, to: work.id)
        let link = box.home.appendingPathComponent("helper-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: bot)

        for (pwd, expected) in [(host.path, bot.path), (link.path, link.path)] {
            let child = Process()
            // `env` sets PWD last, so nothing on the way can correct it.
            child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            child.arguments = ["-i", "HOME=\(box.home.path)", "SPILLOVER_TEST_RUN=1", "PATH=/usr/bin:/bin", "PWD=\(pwd)", builtSpillover.path, "mcp-server"]
            child.currentDirectoryURL = bot
            let input = Pipe(), output = Pipe()
            child.standardInput = input
            child.standardOutput = output
            try child.run()
            let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"where_am_i","arguments":{}}}"#
            try input.fileHandleForWriting.write(contentsOf: Data((request + "\n").utf8))
            try input.fileHandleForWriting.close()
            let answer = output.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()

            let reply = try XCTUnwrap(try JSONSerialization.jsonObject(with: answer) as? [String: Any])
            let content = (reply["result"] as? [String: Any])?["content"] as? [[String: Any]]
            let text = try XCTUnwrap(content?.first?["text"] as? String, "\(reply)")
            let here = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], text)
            XCTAssertEqual(here["folder"] as? String, expected)
            XCTAssertEqual(here["kind"] as? String, "routed")
            XCTAssertEqual((here["account"] as? [String: Any])?["name"] as? String, "Work")
        }
    }

    func testAccountIdsAreHiddenUnderAKeyOfThisInstall() throws {
        let box = try Sandbox()
        let profiles = [Profile.builtInDefault()]
        let key = try Insights.AccountIds.key(home: box.env.home)
        XCTAssertEqual(key.count, 32)
        let file = Insights.AccountIds.keyFile(home: box.env.home)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        XCTAssertEqual(try Insights.AccountIds.key(home: box.env.home), key, "the key is kept")

        let ids = Insights.AccountIds(profiles: profiles, key: key)
        XCTAssertEqual(ids.shown(Profile.defaultID), profiles[0].displayName)
        // An account that is gone has no name left; its id is not shown instead.
        for id in ["work", "jane-doe-example-com", "unknown-account"] {
            let code = ids.code(id)
            XCTAssertTrue(code.hasPrefix("acct-") && code.count == 17, code)
            XCTAssertEqual(ids.shown(id), "removed account (\(code))")
        }
        // Without this install's key the same id gives another value, so guesses can't be checked.
        let other = Insights.AccountIds(profiles: profiles, key: Data(repeating: 7, count: 32))
        XCTAssertNotEqual(other.code("jane-doe-example-com"), ids.code("jane-doe-example-com"))
    }

    func testWhereAmINamesTheAccountMasksItsEmailAndSaysWhatIsLeft() async throws {
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let work = try service.profiles.create(displayName: "jane.doe@example.com")
        let project = try box.mkdir("code/app")
        try service.assign(folder: try box.mkdir("code").path, to: work.id)
        try UsageStore(env: box.env).save(snapshot(work.id, five: 40, seven: 75))

        let (here, text) = try await tool(tools(box, folder: project.path), "where_am_i")
        XCTAssertEqual(here["kind"] as? String, "routed")
        // Its id is made from the email, so it is not shown either.
        XCTAssertEqual(work.id, "jane-doe-example-com")
        let shownName = "j***@example.com"
        XCTAssertEqual(here["account"] as? [String: String], ["name": shownName])
        XCTAssertFalse(text.contains("acct-"))
        XCTAssertEqual(here["computer"] as? [String: String], ["name": "desk-pc", "system": "Linux", "version": "Ubuntu 26.04 LTS"])
        XCTAssertFalse(text.contains("jane.doe@"))
        XCTAssertFalse(text.contains("jane-doe"))
        // The act tool takes that name and says what changed in the same form.
        let elsewhere = try box.mkdir("other").path
        let (changed, changedText) = try await tool(tools(box, .act), "set_folder_account", ["folder": elsewhere, "account": shownName])
        XCTAssertEqual(changed["changed"] as? Bool, true)
        XCTAssertFalse(changedText.contains("jane-doe"))
        XCTAssertEqual(try RouteStore(env: box.env).routes().first { $0.folder == elsewhere }?.profileId, work.id)
        XCTAssertEqual(here["via"] as? String, box.home.appendingPathComponent("code").path)
        let windows = try XCTUnwrap((here["limits"] as? [String: Any])?["windows"] as? [[String: Any]])
        XCTAssertEqual(windows.first { $0["kind"] as? String == "five_hour" }?["leftPercent"] as? Double, 60)
        XCTAssertEqual(windows.first { $0["kind"] as? String == "seven_day" }?["leftPercent"] as? Double, 25)

        // Another folder, given by path: the normal login.
        let (other, _) = try await tool(tools(box), "where_am_i", ["folder": try box.mkdir("elsewhere").path])
        XCTAssertEqual(other["kind"] as? String, "unrouted")
        XCTAssertEqual(other["account"] as? [String: String], ["name": Profile.builtInDefault().displayName])
    }

    func testUsageSumsEachBotsFolderPerAccountAndShowsNoChatText() async throws {
        let box = try Sandbox()
        let bots = box.home.appendingPathComponent(".orca/bots")
        let ops = try box.mkdir(".orca/bots/ops-helper")
        try box.mkdir(".orca/bots/musa-ad-ai-bot")
        let today = ISO8601DateFormatter().string(from: Date())
        let lines = [
            #"{"type":"user","timestamp":"\#(today)","cwd":"\#(ops.path)","message":{"content":"SECRET-CHAT-TEXT about the owner"}}"#,
            #"{"type":"assistant","timestamp":"\#(today)","cwd":"\#(ops.path)","message":{"id":"m1","model":"model-x","usage":{"input_tokens":100,"output_tokens":20},"content":[{"type":"text","text":"SECRET-REPLY"}]}}"#,
            #"{"type":"assistant","timestamp":"\#(today)","cwd":"\#(ops.path)/sub","message":{"id":"m2","model":"model-x","usage":{"input_tokens":5,"output_tokens":5}}}"#,
            #"{"type":"assistant","timestamp":"\#(today)","cwd":"\#(box.home.path)/other","message":{"id":"m3","model":"model-x","usage":{"input_tokens":1000,"output_tokens":0}}}"#,
        ].joined(separator: "\n") + "\n"
        try box.write(".claude/projects/p/c1.jsonl", lines)

        let (usage, text) = try await tool(tools(box, bots: ["Ops Helper", "Musa'ad AI Bot"]), "usage", ["days": 3])
        XCTAssertFalse(text.contains("SECRET"))
        XCTAssertEqual(usage["days"] as? Int, 3)
        let account = try XCTUnwrap((usage["accounts"] as? [[String: Any]])?.first)
        XCTAssertEqual(account["account"] as? [String: String], ["name": Profile.builtInDefault().displayName])
        XCTAssertEqual(account["tokens"] as? Int, 1130)
        let rows = try XCTUnwrap(usage["bots"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["bot"] as? String }, ["Ops Helper", "Musa'ad AI Bot"])
        XCTAssertEqual(rows[0]["tokens"] as? Int, 130)
        XCTAssertEqual(rows[0]["folder"] as? String, ops.path)
        XCTAssertEqual((rows[0]["byAccount"] as? [[String: Any]])?.first?["account"] as? String, Profile.builtInDefault().displayName)
        XCTAssertEqual(rows[1]["tokens"] as? Int, 0)
        XCTAssertEqual(Insights.botFolders(root: bots, names: []).map(\.name), ["musa-ad-ai-bot", "ops-helper"])
        XCTAssertEqual(Insights.botSlug("Musa'ad AI Bot"), "musa-ad-ai-bot")
        XCTAssertEqual(Insights.botSlug("  Clearidian Platform Bot!"), "clearidian-platform-bot")
    }

    func testAccountsGoByNameAndByCodeOnlyWhereTheNameDoesNotTell() throws {
        let p = { (id: String, name: String) in Profile(id: id, displayName: name, configDir: "/x/\(id)") }
        let ids = Insights.AccountIds(
            profiles: [
                Profile.builtInDefault(), p("office", "Work Team"), p("a", "Shared"), p("b", "shared"), p("c", "auto"),
                p("jane-x", "jane@example.com"), p("john-x", "john@example.com"), p("d", "office"), p("e", "Sam \"S\" $1"),
            ], key: Data(repeating: 1, count: 32))
        XCTAssertEqual(ids.shown("office"), "Work Team")
        for (id, name) in [("a", "Shared"), ("b", "shared"), ("c", "auto"), ("jane-x", "j***@example.com"), ("john-x", "j***@example.com"), ("d", "office")] {
            XCTAssertEqual(ids.shown(id), "\(name) (\(ids.code(id)))")
        }
        // Whatever is shown leads back to the account, and so do its code, its name and its name in another case.
        for profile in ids.profiles {
            XCTAssertEqual(try ids.id(given: ids.shown(profile.id)), profile.id)
            XCTAssertEqual(try ids.id(given: ids.code(profile.id)), profile.id)
        }
        XCTAssertEqual(try ids.id(given: "work team"), "office")
        XCTAssertEqual(try ids.id(given: "john@example.com"), "john-x")
        XCTAssertEqual(try ids.id(given: "office"), "d", "a name before an id")
        XCTAssertEqual(try ids.id(given: "auto"), Profile.autoID)
        XCTAssertThrowsError(try ids.id(given: "SHARED")) {
            XCTAssertEqual($0.localizedDescription, "More than one account has that name. Use one of: \(ids.shown("a")), \(ids.shown("b")).")
        }
        XCTAssertThrowsError(try ids.id(given: "ghost")) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("No account has that name. The accounts are: "), $0.localizedDescription)
            XCTAssertFalse($0.localizedDescription.contains("jane@"))
        }
        // In a message and in JSON text; a path keeps no id and no name.
        XCTAssertEqual(ids.hiding(text: "Profile 'office' is missing: /h/.spillover/profiles/office/x"),
            "Profile 'Work Team' is missing: /h/.spillover/profiles/\(ids.code("office"))/x")
        XCTAssertEqual(ids.hiding(text: #"{"account":"e"}"#), #"{"account":"Sam \"S\" $1"}"#)
    }

    func testTimesAreLocalWithTheirZone() throws {
        let at = Date(timeIntervalSince1970: 1_797_438_780)
        for (zone, text) in [
            ("Asia/Riyadh", "2026-12-16 19:33 +03"), ("Asia/Kolkata", "2026-12-16 22:03 +0530"), ("America/New_York", "2026-12-16 11:33 -05"),
            ("UTC", "2026-12-16 16:33 +00"),
        ] {
            let z = try XCTUnwrap(TimeZone(identifier: zone))
            XCTAssertEqual(LocalTime.text(at, zone: z), text)
            XCTAssertEqual(LocalTime.date(text, zone: TimeZone(identifier: "UTC")!), at)
            XCTAssertEqual(LocalTime.date(String(text.prefix(16)), zone: z), at, "without a zone it is local")
            XCTAssertEqual(LocalTime.localizing(#"{"startedAt":"2026-12-16T16:33:00Z","b":"2026-12-16T16:33:07.123Z"}"#, zone: z),
                #"{"startedAt":"\#(text)","b":"\#(text)"}"#)
        }
        // Summer time is the zone's of that day.
        XCTAssertEqual(LocalTime.text(Date(timeIntervalSince1970: 1_782_000_000), zone: TimeZone(identifier: "America/New_York")!), "2026-06-20 20:00 -04")
        let riyadh = TimeZone(identifier: "Asia/Riyadh")!
        XCTAssertEqual(LocalTime.date("2026-12-16", zone: riyadh), ISO8601DateFormatter().date(from: "2026-12-15T21:00:00Z"))
        XCTAssertEqual(LocalTime.date("2026-12-16T16:33:00Z", zone: riyadh), at)
        XCTAssertNil(LocalTime.date("yesterday", zone: riyadh))
        for kept in ["/backups/2026-12-16T16:33:00Z/x", "run-2026-12-16T16:33:00Z", "2026-99-99T99:99:99Z"] {
            XCTAssertEqual(LocalTime.localizing(kept, zone: riyadh), kept)
        }
    }

    /// No time of any read tool is left in UTC.
    func testEveryReadToolShowsLocalTimes() async throws {
        let box = try Sandbox()
        let now = Date(timeIntervalSince1970: 1_797_438_780)
        try UsageStore(env: box.env).save(snapshot(Profile.defaultID, five: 90, seven: 75, now: now))
        try box.write(".spillover/logs/launch.log", "2026-12-16T16:00:00Z mode=shellShim profile=default result=refused:capped cwd=/p\n", mode: 0o600)
        let server = tools(box, now: { now })
        var texts: [String: String] = [:]
        for name in server.toolNames { texts[name] = try await tool(server, name).text }
        for (name, text) in texts {
            XCTAssertNil(text.range(of: #"\d{4}-\d\d-\d\dT"#, options: .regularExpression), "\(name): \(text)")
        }
        XCTAssertTrue(try XCTUnwrap(texts["where_am_i"]).contains(#""resetsAt":"2026-12-16 21:33 +03""#), texts["where_am_i"]!)
        XCTAssertTrue(try XCTUnwrap(texts["limit_forecast"]).contains(#""capturedAt":"2026-12-16 19:33 +03""#))
        XCTAssertTrue(try XCTUnwrap(texts["moves_timeline"]).contains(#""at":"2026-12-16 19:00 +03""#))
        XCTAssertTrue(try XCTUnwrap(texts["delegate_spend"]).contains(#""zone":"+03""#))
    }

    func testTheComputerHasANameAndASystem() throws {
        let here = Computer.current()
        XCTAssertFalse(here.name.isEmpty)
        #if os(macOS)
        XCTAssertEqual(here.system, "macOS")
        XCTAssertNotNil(here.version.range(of: #"^\d+\.\d+"#, options: .regularExpression))
        #else
        XCTAssertEqual(here.system, "Linux")
        #endif
        XCTAssertEqual(Computer.distribution(osRelease: "NAME=\"Ubuntu\"\nVERSION_ID=\"26.04\"\nPRETTY_NAME=\"Ubuntu 26.04 LTS\"\n"), "Ubuntu 26.04 LTS")
        XCTAssertEqual(Computer.distribution(osRelease: "NAME=Arch\nVERSION_ID=1\n"), "Arch 1")
        XCTAssertNil(Computer.distribution(osRelease: "nothing"))
    }

    // MARK: Delegates now

    func testDelegatesStatusSaysWhatIsOnAndForWhichFoldersAndOnlyLooks() async throws {
        let box = try Sandbox(processEnv: ["PATH": "/usr/bin:/bin"])
        let runner = FakeRunner()
        var up = false
        runner.handler = { exe, _ in CommandResult(status: exe.hasSuffix("/curl") && up ? 0 : 7) }
        let server = tools(box, runner: runner)
        let bare = try await tool(server, "delegates_status").json
        XCTAssertEqual(bare["delegating"] as? String, "running")
        XCTAssertEqual((bare["gateway"] as? [String: Any])?["state"] as? String, "not installed")
        XCTAssertEqual((bare["folders"] as? [Any])?.count, 0)
        XCTAssertTrue(try XCTUnwrap(bare["summary"] as? String).contains("No folder is set to run on a delegate tier."))

        let delegates = Delegates(env: box.env, runner: runner, supervisor: .none)
        try delegates.addProvider(name: "acme", kind: .openai, baseURL: "https://api.acme.example/v1", models: ["alpha-1"])
        try delegates.setTier(.quick, models: ["alpha-1"], claude: .haiku)
        let bulk = try box.mkdir("bulk").path, plain = try box.mkdir("plain").path
        try FolderModels(env: box.env).set(folder: bulk, to: .tier(.quick))
        try FolderModels(env: box.env).set(folder: plain, to: .claude(.sonnet))
        try box.fakeExecutable(".spillover/delegate/venv/bin/litellm")
        try Data("\(Delegates.litellmVersion)\n".utf8).write(to: delegates.installStamp)
        func files() -> [String] { (FileManager.default.enumerator(atPath: box.home.path)?.allObjects as? [String] ?? []).sorted() }
        let before = files()

        let stopped = try await tool(server, "delegates_status").json
        XCTAssertEqual((stopped["gateway"] as? [String: Any])?["state"] as? String, "stopped")
        up = true
        runner.gateway(in: delegates.folder.path)
        try delegates.pause()
        let (now, text) = try await tool(server, "delegates_status")
        XCTAssertEqual(now["delegating"] as? String, "paused")
        XCTAssertEqual((now["gateway"] as? [String: Any])?["answering"] as? Bool, true)
        let folders = try XCTUnwrap(now["folders"] as? [[String: Any]])
        XCTAssertEqual(folders.map { $0["folder"] as? String }, [bulk, plain])
        XCTAssertEqual(folders.map { $0["runsOn"] as? String }, ["Quick tier", "Claude Sonnet"])
        XCTAssertEqual(folders.map { $0["delegateTier"] as? Bool }, [true, false])
        XCTAssertEqual(folders.map { $0["modelNow"] as? String }, ["haiku", "sonnet"], "paused, the tier's chats start on its Claude model")
        XCTAssertTrue(text.contains("Delegating is paused. The gateway is up and answers. Folders set to run on a delegate tier: \(bulk) (Quick tier)."), text)
        try delegates.resume()
        let resumed = try await tool(server, "delegates_status").json
        XCTAssertEqual((resumed["folders"] as? [[String: Any]])?.first?["modelNow"] as? String, "alpha-1")

        // Another home's gateway is not this home's, and the answer says so.
        runner.processes = [:]
        runner.gateway(in: "/elsewhere/.spillover/delegate")
        let theirs = try await tool(server, "delegates_status").json["gateway"] as? [String: Any]
        XCTAssertEqual(theirs?["answering"] as? Bool, false)
        XCTAssertTrue(try XCTUnwrap(theirs?["note"] as? String).contains("another Spillover home"))

        // It asked, and did nothing: no signal, no program but the health check, no file.
        XCTAssertEqual(runner.signals, [])
        XCTAssertEqual(Set(runner.calls.map { ($0.executable as NSString).lastPathComponent }), ["curl"])
        XCTAssertEqual(files().filter { !$0.hasSuffix("gateway.lock") }, before)
    }

    /// The words of the two questions a small model has to place.
    func testDescriptionsNameWhatPeopleAskFor() throws {
        let box = try Sandbox()
        let tools = SpilloverMcpTools(env: box.env, mode: .readOnly, callerFolder: "/", botNames: { [] }).tools()
        func named(_ words: String...) -> [String] {
            tools.filter { t in words.allSatisfy { t.description.lowercased().contains($0) } }.map(\.name)
        }
        XCTAssertEqual(named("delegates", "folders"), ["delegates_status"])
        XCTAssertEqual(named("which", "system"), ["where_am_i"])
        XCTAssertEqual(named("linux", "macos"), ["where_am_i"])
    }

    func testForecastSaysHowItIsComputedAndWhenTheLimitIsReached() async throws {
        let box = try Sandbox()
        let now = Date()
        // Five-hour window, three hours in, 90% used: 30%/h, the limit in 20 minutes.
        try UsageStore(env: box.env).save(UsageSnapshot(profileId: Profile.defaultID, capturedAt: now, windows: [
            .init(kind: .fiveHour, usedPercentage: 90, resetsAt: now.addingTimeInterval(2 * 3600))
        ]))
        let server = SpilloverMcpTools(env: box.env, mode: .readOnly, callerFolder: box.home.path, now: { now }, botNames: { [] })
            .server(version: "t")
        let (forecast, _) = try await tool(server, "limit_forecast")
        XCTAssertTrue((forecast["method"] as? String ?? "").contains("percent used divided by the time since the window started"))
        let account = try XCTUnwrap((forecast["accounts"] as? [[String: Any]])?.first)
        let w = try XCTUnwrap((account["windows"] as? [[String: Any]])?.first)
        XCTAssertEqual(w["outlook"] as? String, "runsOut")
        XCTAssertEqual(try XCTUnwrap(w["burnPerHour"] as? Double), 30, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(w["hoursToLimit"] as? Double), 0.33, accuracy: 0.05)
        XCTAssertEqual(w["leftPercent"] as? Double, 10)
        XCTAssertNotNil(w["resetsAt"])
    }

    func testTimelineIsNewestFirstLimitedAndCarriesNoTitles() async throws {
        let box = try Sandbox()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let stamp = { (d: Date) in ISO8601DateFormatter().string(from: d) }
        try box.write(".spillover/logs/launch.log", [
            "\(stamp(t0)) mode=shellShim profile=work result=routed+handoff:default+moved+mcp cwd=/p/one",
            "\(stamp(t0.addingTimeInterval(60))) mode=shellShim profile=work result=refused:capped cwd=/p/two",
            "\(stamp(t0.addingTimeInterval(120))) mode=shellShim profile=work result=routed+mcp cwd=/p/three",
            "garbage line",
        ].joined(separator: "\n") + "\n", mode: 0o600)
        let record = ConnectionMoveRecord(
            id: "r1", conversationId: "11111111-2222-3333-4444-555555555555", folder: "/p/four", herdrTerminal: "t1", herdrSocket: nil,
            space: nil, tab: nil, title: "SECRET TITLE", claudeOptions: [], herdrSnapshot: nil, account: nil, orcaWorkspace: nil,
            orcaTerminal: nil, forced: false, status: .moved, reason: nil, warning: nil, startedAt: t0.addingTimeInterval(180),
            finishedAt: t0.addingTimeInterval(200))
        try ConnectionMoveStore(env: box.env).save(record)

        let server = tools(box)
        let (all, text) = try await tool(server, "moves_timeline")
        XCTAssertFalse(text.contains("SECRET"))
        XCTAssertFalse(text.contains("11111111-2222"))
        let events = try XCTUnwrap(all["events"] as? [[String: Any]])
        XCTAssertEqual(events.map { $0["kind"] as? String }, ["moveToOrca", "capRefused", "move"])
        XCTAssertEqual(events[0]["from"] as? String, "herdr", "an app, not an account")
        XCTAssertEqual(events[0]["to"] as? String, "orca")
        XCTAssertEqual(events[2]["from"] as? String, Profile.builtInDefault().displayName)
        let ids = Insights.AccountIds(profiles: [], key: try Insights.AccountIds.key(home: box.env.home))
        XCTAssertEqual(events[2]["to"] as? String, ids.shown("work"))
        XCTAssertEqual(events[2]["folder"] as? String, "/p/one")
        XCTAssertEqual(all["more"] as? Bool, false)
        // Times are local, and one can be given back as it was shown.
        XCTAssertEqual(events[1]["at"] as? String, "2027-01-15 11:01 +03")
        let (again, _) = try await tool(server, "moves_timeline", ["since": "2027-01-15 11:01 +03"])
        XCTAssertEqual((again["events"] as? [[String: Any]])?.count, 2)

        let (limited, _) = try await tool(server, "moves_timeline", ["limit": 1])
        XCTAssertEqual((limited["events"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(limited["more"] as? Bool, true)
        let (recent, _) = try await tool(server, "moves_timeline", ["since": stamp(t0.addingTimeInterval(30))])
        XCTAssertEqual((recent["events"] as? [[String: Any]])?.map { $0["kind"] as? String }, ["moveToOrca", "capRefused"])
        let bad = try await call(server, "tools/call", ["name": "moves_timeline", "arguments": ["since": "yesterday"]])
        XCTAssertEqual(errorMessage(bad)?.code, -32602)
    }

    func testDelegateSpendSplitsDayAndNight() async throws {
        let utc = TimeZone(identifier: "UTC")!
        let ledger = [
            #"{"ts":"2026-12-10T10:00:00","model":"day-model","outcome":"success","input_tokens":100,"output_tokens":10}"#,
            #"{"ts":"2026-12-10T18:30:00","model":"night-model","outcome":"success","input_tokens":40,"output_tokens":4}"#,
            #"{"ts":"2026-12-11T02:59:00","model":"night-model","outcome":"failure","input_tokens":1,"output_tokens":0}"#,
            #"{"ts":"2026-12-11T03:00:00","model":"day-model","outcome":"success","input_tokens":7,"output_tokens":3}"#,
            #"{"ts":"2026-12-11T04:00:00","model":"image-model","call_type":"image_generation","outcome":"success"}"#,
            #"{"ts":"2026-11-01T10:00:00","model":"old","outcome":"success","input_tokens":999}"#,
            "not json",
        ].joined(separator: "\n")
        let since = ISO8601DateFormatter().date(from: "2026-12-10T00:00:00Z")!
        let s = Insights.spend(ledger: ledger, since: since, nightStart: "17:00", nightEnd: "03:00", timeZone: utc)
        XCTAssertEqual(s.day.calls, 2)
        XCTAssertEqual(s.day.tokensOffClaude, 120)
        XCTAssertEqual(s.night.calls, 2)
        XCTAssertEqual(s.night.failures, 1)
        XCTAssertEqual(s.night.tokensOffClaude, 45)
        XCTAssertEqual(s.byModel.map(\.model), ["day-model", "night-model"])
        XCTAssertEqual(s.since, "2026-12-10")

        // Through the tool, from the ledger `spillover delegate usage` reads.
        let box = try Sandbox()
        let now = Date()
        let ts = { (d: Date) -> String in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = utc
            f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            return f.string(from: d)
        }
        try box.write(".spillover/delegate/usage.jsonl", #"{"ts":"\#(ts(now))","model":"m","outcome":"success","input_tokens":3,"output_tokens":2}"# + "\n", mode: 0o600)
        let (spend, _) = try await tool(tools(box), "delegate_spend", ["days": 1])
        let day = (spend["day"] as? [String: Any])?["tokensOffClaude"] as? Int ?? 0
        let night = (spend["night"] as? [String: Any])?["tokensOffClaude"] as? Int ?? 0
        XCTAssertEqual(day + night, 5)
    }

    // MARK: Act tools (each through the core function its CLI command uses)

    func testSetFolderAccountIsTheRouteSetPathAndSaysHowToUndo() async throws {
        let box = try Sandbox()
        let work = try AppService(env: box.env).profiles.create(displayName: "work")
        let folder = try box.mkdir("proj").path
        let server = tools(box, .act)
        let (set, _) = try await tool(server, "set_folder_account", ["folder": folder, "account": work.id])
        XCTAssertEqual(set["changed"] as? Bool, true)
        XCTAssertEqual(set["undo"] as? String, "set_folder_account folder=\(folder) account=none")
        XCTAssertEqual(try RouteStore(env: box.env).routes().map(\.profileId), [work.id])

        // The CLI's `route set` (AppService.assign) in another home leaves the same routes.
        let twin = try Sandbox()
        let twinWork = try AppService(env: twin.env).profiles.create(displayName: "work")
        _ = try AppService(env: twin.env).assign(folder: try twin.mkdir("proj").path, to: twinWork.id)
        XCTAssertEqual(try RouteStore(env: twin.env).routes().map(\.profileId), try RouteStore(env: box.env).routes().map(\.profileId))

        let (again, _) = try await tool(server, "set_folder_account", ["folder": folder, "account": work.id])
        XCTAssertEqual(again["changed"] as? Bool, false)
        let (undone, _) = try await tool(server, "set_folder_account", ["folder": folder, "account": "none"])
        XCTAssertEqual(undone["changed"] as? Bool, true)
        XCTAssertTrue(try RouteStore(env: box.env).routes().isEmpty)
        // An account that does not exist: the tool reports the core's refusal.
        let reply = try await call(server, "tools/call", ["name": "set_folder_account", "arguments": ["folder": folder, "account": "ghost"]])
        XCTAssertEqual((reply["result"] as? [String: Any])?["isError"] as? Bool, true)
    }

    func testClearingAFoldersAccountSaysWhatItsChatsFollowNow() async throws {
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let work = try service.profiles.create(displayName: "Work"), play = try service.profiles.create(displayName: "Play")
        let parent = try box.mkdir("code").path, child = try box.mkdir("code/app").path, alone = try box.mkdir("alone").path
        let server = tools(box, .act)
        func set(_ folder: String, _ account: String) async throws -> (summary: String, undo: String?, detail: [String: String]) {
            let (json, text) = try await tool(server, "set_folder_account", ["folder": folder, "account": account])
            XCTAssertFalse(text.contains("acct-") && !text.contains("removed account"), text)
            return (json["summary"] as? String ?? "", json["undo"] as? String, json["detail"] as? [String: String] ?? [:])
        }
        /// Runs an undo line as the call it names.
        func run(undo: String?) async throws {
            let account = try XCTUnwrap(undo?.components(separatedBy: " account=").last).replacingOccurrences(of: "\"", with: "")
            let folder = try XCTUnwrap(undo?.components(separatedBy: " account=").first?.components(separatedBy: " folder=").last)
            _ = try await tool(server, "set_folder_account", ["folder": folder, "account": account])
        }
        func route(_ folder: String) throws -> String? { try service.routes.routes().first { $0.folder == folder }?.profileId }

        // It follows its parent folder.
        _ = try await set(parent, play.id)
        _ = try await set(child, work.id)
        let cleared = try await set(child, "none")
        XCTAssertEqual(cleared.summary, "\(child) has no account of its own now (it had Work). New chats there follow \(parent): Play.")
        XCTAssertEqual(cleared.detail, ["before": "Work", "after": "none"])
        XCTAssertEqual(cleared.undo, "set_folder_account folder=\(child) account=\"Work\"")
        try await run(undo: cleared.undo)
        XCTAssertEqual(try route(child), work.id)

        // No parent has one: the default account. Auto is named as it is, before and after.
        let auto = try await set(alone, "auto")
        XCTAssertEqual(auto.summary, "\(alone): none → auto. Spillover picks the account for new chats there. Auto may use every account.")
        XCTAssertEqual(auto.detail, ["before": "none", "after": "auto"])
        let gone = try await set(alone, "none")
        XCTAssertEqual(gone.summary, "\(alone) has no account of its own now (it had auto). New chats there use the default account.")
        XCTAssertEqual(gone.detail, ["before": "auto", "after": "none"])
        XCTAssertEqual(gone.undo, "set_folder_account folder=\(alone) account=auto")
        try await run(undo: gone.undo)
        XCTAssertEqual(try route(alone), Profile.autoID)
        let fixed = try await set(alone, work.id)
        XCTAssertEqual(fixed.summary, "\(alone): auto → Work. New chats there start on it.")
        try await run(undo: fixed.undo)
        XCTAssertEqual(try route(alone), Profile.autoID)
        let same = try await set(alone, "auto")
        XCTAssertEqual(same.summary, "\(alone) already uses auto. Auto may use every account.")

        // The old account was removed since: no call can bring it back, so none is offered.
        try box.write(".spillover/routes.json", box.read(box.env.paths.routesFile).replacingOccurrences(of: "\"auto\"", with: "\"removed-account\""), mode: 0o600)
        let orphan = try await set(alone, "none")
        XCTAssertNil(orphan.undo)
        XCTAssertFalse(orphan.summary.contains("removed-account"))
    }

    // MARK: A folder limited to chosen accounts

    /// A home with a folder and three accounts, the act server, and the folder's route.
    private struct Limited {
        let box: Sandbox, service: AppService, server: McpServer, folder: String
        let one: Profile, two: Profile, other: Profile
        func route() throws -> Route? { try service.routes.route(on: folder) }
    }

    private func limited() throws -> Limited {
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let one = try service.profiles.create(displayName: "Org A"), two = try service.profiles.create(displayName: "Org B")
        let other = try service.profiles.create(displayName: "Third")
        return Limited(
            box: box, service: service, server: tools(box, .act), folder: try box.mkdir("bots").path, one: one, two: two, other: other)
    }

    private func set(_ l: Limited, _ account: String, _ accounts: Any? = nil) async throws -> [String: Any] {
        var arguments: [String: Any] = ["folder": l.folder, "account": account]
        arguments["accounts"] = accounts
        return try await tool(l.server, "set_folder_account", arguments).json
    }

    /// Makes the calls an undo names, exactly as written.
    private func run(undo: Any?, _ l: Limited) async throws {
        for step in try XCTUnwrap(undo as? String).components(separatedBy: ", then ") {
            let parts = step.components(separatedBy: " account=")
            XCTAssertEqual(parts.first, "set_folder_account folder=\(l.folder)")
            let rest = try XCTUnwrap(parts.last).components(separatedBy: " accounts=")
            let list = try rest.count > 1 ? JSONSerialization.jsonObject(with: Data(rest[1].utf8)) : nil
            _ = try await set(l, rest[0].replacingOccurrences(of: "\"", with: ""), list)
        }
    }

    func testUndoOfAFoldersAccountRestoresTheExactChoice() async throws {
        let l = try limited()
        let auto = Profile.autoID, a = l.one.id, b = l.two.id, c = l.other.id
        /// The folder before, then the call to undo.
        let starts: [(String, AutoAccountsChange)?] = [(auto, .only([a, b])), (auto, .all), (c, .all), nil]
        let calls: [(String, Any?)] = [
            (c, nil), ("none", nil), (auto, ["all"]), (auto, ["Third"]), (auto, ["Org B", "Third"]), (auto, nil), ("Org A", nil),
        ]
        for start in starts {
            for keptOnOneAccount in [false, true] {
                for (account, accounts) in calls {
                    try l.service.assign(folder: l.folder, to: auto, accounts: .all)
                    try l.service.unassign(folder: l.folder)
                    if let start { try l.service.assign(folder: l.folder, to: start.0, accounts: start.1 == .all && start.0 != auto ? .keep : start.1) }
                    // A choice that waits on a folder that is on one account.
                    if keptOnOneAccount, start != nil { try l.service.assign(folder: l.folder, to: c) }
                    let before = try l.route(), choice = try l.service.routes.choice(on: l.folder)
                    let answer = try await set(l, account, accounts)
                    let after = try l.route()
                    let what = "\(before?.profileId ?? "none") \(before?.accounts ?? []) → \(account) \(accounts ?? "")"
                    XCTAssertEqual(answer["changed"] as? Bool, before?.profileId != after?.profileId || before?.accounts != after?.accounts, what)
                    guard answer["changed"] as? Bool == true else { continue }
                    try await run(undo: answer["undo"], l)
                    XCTAssertEqual(try l.route()?.profileId, before?.profileId, what)
                    XCTAssertEqual(try l.service.routes.choice(on: l.folder), choice, what)
                }
            }
        }
    }

    func testSetFolderAccountLimitsAutoAndSaysWhichAccountsAreInPlay() async throws {
        let l = try limited()
        let first = try await set(l, "auto", ["Org A", "Org B"])
        XCTAssertEqual(try l.route()?.autoAccounts, [l.one.id, l.two.id])
        XCTAssertEqual(first["detail"] as? [String: String], ["before": "none", "after": "auto, only Org A, Org B"])
        XCTAssertTrue((first["summary"] as? String ?? "").contains("none → auto, only Org A, Org B."))
        // The same accounts in another order, and plain auto: the choice stays, and is said.
        for accounts in [["Org B", "Org A"], nil] as [[String]?] {
            let same = try await set(l, "auto", accounts)
            XCTAssertEqual(same["changed"] as? Bool, false)
            XCTAssertTrue((same["summary"] as? String ?? "").contains("already uses auto, only Org A, Org B."), "\(same)")
            XCTAssertEqual(try l.route()?.autoAccounts, [l.one.id, l.two.id])
        }
        // One account and back.
        let fixed = try await set(l, "Third")
        XCTAssertTrue((fixed["summary"] as? String ?? "").hasSuffix("Back on auto, it uses only Org A, Org B again."), "\(fixed)")
        let back = try await set(l, "auto")
        XCTAssertTrue((back["summary"] as? String ?? "").contains("Third → auto, only Org A, Org B."))
        XCTAssertEqual(try l.route()?.autoAccounts, [l.one.id, l.two.id])
        let all = try await set(l, "auto", ["all"])
        XCTAssertTrue((all["summary"] as? String ?? "").hasSuffix("Auto may use every account."))
        XCTAssertNil(try l.route()?.accounts)

        // Refused, with nothing changed.
        _ = try await set(l, "auto", ["Org A"])
        let before = l.box.read(l.box.env.paths.routesFile)
        for (account, accounts) in [
            ("auto", []), ("auto", ["ghost"]), ("auto", ["Org A", "ghost"]), ("auto", ["auto"]), ("auto", ["none"]), ("auto", ["all", "Org A"]),
            ("auto", "Org A"), ("auto", [1]), ("Third", ["Org A"]), ("none", ["Org A"]),
        ] as [(String, Any)] {
            let reply = try await call(l.server, "tools/call", [
                "name": "set_folder_account", "arguments": ["folder": l.folder, "account": account, "accounts": accounts],
            ])
            XCTAssertTrue(reply["error"] != nil || (reply["result"] as? [String: Any])?["isError"] as? Bool == true, "\(account) \(accounts): \(reply)")
            XCTAssertEqual(l.box.read(l.box.env.paths.routesFile), before, "\(account) \(accounts)")
        }
    }

    func testAnUnreadableAutoFileIsNotReadAsEveryAccount() async throws {
        let l = try limited()
        _ = try await set(l, "auto", ["Org A"])
        try l.box.write(".spillover/auto.json", "{ not json", mode: 0o600)
        for answer in [try await set(l, "auto"), try await set(l, "auto", ["Org B"])] {
            let summary = try XCTUnwrap(answer["summary"] as? String)
            XCTAssertFalse(summary.contains("every account"), summary)
            XCTAssertTrue(summary.contains("Claude does not start there"), summary)
        }
    }

    func testAnUndoLeavesOutAccountsRemovedSince() async throws {
        let l = try limited()
        _ = try await set(l, "auto", ["Org A", "Org B"])
        try l.service.removeProfile(id: l.one.id, unassign: false, deleteDirectory: false)
        let some = try await set(l, "none")
        // The choice is still the folder's, with the removed account in it.
        XCTAssertEqual(some["undo"] as? String, "set_folder_account folder=\(l.folder) account=auto")
        try await run(undo: some["undo"], l)
        XCTAssertEqual(try l.route()?.autoAccounts, [l.one.id, l.two.id])
        let other = try await set(l, "auto", ["Third"])
        XCTAssertEqual(other["undo"] as? String, "set_folder_account folder=\(l.folder) account=auto accounts=[\"Org B\"]")
        try await run(undo: other["undo"], l)
        try l.service.removeProfile(id: l.two.id, unassign: false, deleteDirectory: false)
        // Never offered as an auto that may use every account.
        let none = try await set(l, "auto", ["Third"])
        XCTAssertNil(none["undo"] as? String)
    }

    func testPlainAutoBelowALimitedFolderSaysWhoseAccountsItTakesAndUndoIsExact() async throws {
        let l = try limited()
        let sub = try l.box.mkdir("bots/sub").path
        _ = try await set(l, "auto", ["Org A"])
        func call(_ account: String, _ accounts: [String]? = nil) async throws -> [String: Any] {
            var arguments: [String: Any] = ["folder": sub, "account": account]
            arguments["accounts"] = accounts
            return try await tool(l.server, "set_folder_account", arguments).json
        }
        let taken = try await call("auto")
        XCTAssertTrue((taken["summary"] as? String ?? "").contains("none → auto, only Org A."), "\(taken)")
        XCTAssertTrue((taken["summary"] as? String ?? "").hasSuffix("These are the accounts chosen for \(l.folder). With accounts=[\"all\"] it may use every account."), "\(taken)")
        // Changing the folder above names the one with a copy.
        let changed = try await set(l, "auto", ["Org B"])
        XCTAssertTrue((changed["summary"] as? String ?? "").hasSuffix("Folders below it that keep their own copy of the earlier accounts: \(sub)."), "\(changed)")
        _ = try await set(l, "auto", ["Org A"])
        // Taking the account away says that the choice stays, and auto that it is the earlier one.
        let none = try await call("none"), again = try await call("none"), back = try await call("auto")
        for answer in [none, again] { XCTAssertTrue((answer["summary"] as? String ?? "").hasSuffix("Back on auto, it uses only Org A again."), "\(answer)") }
        XCTAssertTrue((back["summary"] as? String ?? "").contains("chosen for this folder earlier. With accounts=[\"all\"]"), "\(back)")
        // One given every account gets every account back, not the parent's.
        _ = try await call("auto", ["all"])
        let fixed = try await call("Third")
        XCTAssertEqual(fixed["undo"] as? String, "set_folder_account folder=\(sub) account=auto accounts=[\"all\"]")
    }

    func testWhereAmIReportsTheChosenAccountsAndTheirNotes() async throws {
        let l = try limited()
        let before = try await tool(l.server, "where_am_i", ["folder": l.folder]).json
        XCTAssertNil(before["autoAccounts"])
        _ = try await set(l, "auto", ["Org A", "Org B"])
        try l.service.removeProfile(id: l.two.id, unassign: false, deleteDirectory: false)
        let child = try l.box.mkdir("bots/one").path
        let (json, text) = try await tool(l.server, "where_am_i", ["folder": child])
        let chosen = try XCTUnwrap(json["autoAccounts"] as? [String: Any], text)
        XCTAssertEqual(chosen["setOn"] as? String, l.folder)
        let accounts = try XCTUnwrap(chosen["accounts"] as? [[String: Any]])
        XCTAssertEqual(accounts.first?["name"] as? String, "Org A")
        XCTAssertEqual(accounts.last?["problem"] as? String, "removed")
        let notes = try XCTUnwrap(chosen["notes"] as? [String])
        XCTAssertTrue(notes.contains { $0.contains("removed account (acct-") && $0.contains("was removed") }, "\(notes)")
        XCTAssertFalse(text.contains(l.two.id) || text.contains(l.one.id), text)
    }

    /// The refusals and notes about chosen accounts name accounts and give commands with ids in them.
    func testChosenAccountMessagesShowNoIdsOrEmails() async throws {
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let jane = try service.profiles.create(displayName: "jane.doe@example.com")
        let sam = try service.profiles.create(displayName: "sam.poe@example.com")
        let folder = try box.mkdir("bots").path
        try service.assign(folder: folder, to: Profile.autoID, accounts: .only([sam.id, jane.id]))
        let server = tools(box, .act)
        func check(_ name: String, _ arguments: [String: Any]) async throws -> String {
            let reply = try await call(server, "tools/call", ["name": name, "arguments": arguments])
            let text = String(decoding: try JSONSerialization.data(withJSONObject: reply, options: [.withoutEscapingSlashes]), as: UTF8.self)
            for raw in [jane.id, sam.id, "jane.doe@", "sam.poe@"] { XCTAssertFalse(text.contains(raw), "\(name) \(arguments) shows \(raw): \(text)") }
            return text
        }
        let here = try await check("where_am_i", ["folder": folder])
        XCTAssertTrue(here.contains("j***@example.com"), here)
        // Every chosen account removed: the refusal names them.
        try service.removeProfile(id: sam.id, unassign: false, deleteDirectory: false)
        _ = try await check("where_am_i", ["folder": folder])
        try service.removeProfile(id: jane.id, unassign: false, deleteDirectory: false)
        let refused = try await check("where_am_i", ["folder": folder])
        XCTAssertTrue(refused.contains("was removed"), refused)
        // The same refusal made for the terminal names removed accounts by id; an answer that
        // carries it along hides them.
        guard case .refused(let plain) = Resolver(env: box.env).resolve(cwd: folder, record: false) else { return XCTFail("not refused") }
        XCTAssertTrue(plain.message.contains("'\(sam.id)'"), plain.message)
        let carried = try SpilloverMcpTools(env: box.env, mode: .act, callerFolder: folder).accountIds().hiding(text: plain.message)
        for raw in [jane.id, sam.id] { XCTAssertFalse(carried.contains(raw), carried) }
        for account in ["auto", "none"] { _ = try await check("set_folder_account", ["folder": folder, "account": account]) }

        // The refusal of a chat held elsewhere, as any tool that passes it on shows it.
        let ids = Insights.AccountIds(profiles: [jane, sam], key: try Insights.AccountIds.key(home: box.env.home))
        let limit = AutoAccounts(folder: folder, accounts: [
            .init(id: jane.id, name: ids.shown(jane.id), problem: nil, organization: true, receivesMoves: false, full: false),
        ], allFull: false, roomAt: nil, notes: [])
        let text = ids.hiding(text: limit.cannotContinue(holder: sam.id, name: ids.shown(sam.id)))
        XCTAssertTrue(text.contains("org-moves") && text.contains("--accounts"), text)
        for raw in [jane.id, sam.id] { XCTAssertFalse(text.contains(raw), text) }
    }

    // MARK: No raw ids or emails in any answer

    /// Every tool, called where its answer or error has an account in it. A tool added without a
    /// call here fails the test.
    func testNoAnswerShowsARawAccountIdOrEmail() async throws {
        let box = try Sandbox()
        let service = AppService(env: box.env)
        let jane = try service.profiles.create(displayName: "jane.doe@example.com")
        let broken = try service.profiles.create(displayName: "sam.poe@example.com")
        let a = try box.mkdir("a").path, b = try box.mkdir("b").path, c = try box.mkdir("c").path
        try service.assign(folder: a, to: jane.id)
        try service.assign(folder: b, to: broken.id)
        try service.assign(folder: c, to: jane.id)
        // b's account lost its folder; c's account was removed.
        try FileManager.default.removeItem(atPath: try XCTUnwrap(broken.configDir))
        let routes = box.read(box.env.paths.routesFile)
        let at = try XCTUnwrap(routes.range(of: jane.id, options: .backwards))
        try box.write(".spillover/routes.json", routes.replacingCharacters(in: at, with: "kim-roe-example-com"), mode: 0o600)
        try UsageStore(env: box.env).save(snapshot(jane.id, five: 40, seven: 75))
        let stamp = ISO8601DateFormatter().string(from: Date())
        try box.write(".spillover/logs/launch.log", "\(stamp) mode=shellShim profile=\(jane.id) result=routed+handoff:kim-roe-example-com cwd=\(a)\n", mode: 0o600)
        let log = #"{"type":"assistant","timestamp":"\#(stamp)","cwd":"\#(a)","message":{"id":"m1","model":"m","usage":{"input_tokens":1,"output_tokens":2}}}"# + "\n"
        let janes = try XCTUnwrap(jane.configDir)
        try FileManager.default.createDirectory(atPath: janes + "/projects/p", withIntermediateDirectories: true)
        try log.write(toFile: janes + "/projects/p/c.jsonl", atomically: true, encoding: .utf8)
        _ = try McpLogins(env: box.env).add(name: "alpha", url: "https://a.example.com/mcp", token: "t")
        let key = try Insights.AccountIds.key(home: box.env.home)
        let shownJane = "j***@example.com"
        let kim = Insights.AccountIds(profiles: [], key: key).code("kim-roe-example-com")

        let calls: [(String, [String: Any])] = [
            ("where_am_i", ["folder": a]), ("where_am_i", ["folder": b]), ("where_am_i", ["folder": c]),
            ("usage", [:]), ("limit_forecast", [:]), ("moves_timeline", [:]), ("delegate_spend", [:]), ("delegates_status", [:]),
            ("move_chat", ["pid": 999_999]), ("move_chat_to_orca", ["terminal": "t1"]),
            ("set_folder_account", ["folder": b, "account": "none"]), ("set_folder_account", ["folder": c, "account": "kim-roe-example-com"]),
            ("set_folder_account", ["folder": c, "account": shownJane]), ("set_folder_account", ["folder": c, "account": "auto"]),
            ("pause_delegates", ["action": "pause"]), ("switch_mcp_server", ["name": "alpha", "on": false, "folder": a]),
        ]
        let server = tools(box, .act, bots: [])
        XCTAssertEqual(Set(calls.map(\.0)), Set(server.toolNames), "every tool is called")
        var all = ""
        for (name, arguments) in calls {
            let reply = try await call(server, "tools/call", ["name": name, "arguments": arguments])
            let text = String(decoding: try JSONSerialization.data(withJSONObject: reply, options: [.withoutEscapingSlashes]), as: UTF8.self)
            for raw in [jane.id, broken.id, "kim-roe-example-com", "jane.doe@", "sam.poe@"] {
                XCTAssertFalse(text.contains(raw), "\(name) \(arguments) shows \(raw): \(text)")
            }
            all += text
        }
        // The accounts were there to be shown.
        XCTAssertTrue(all.contains(shownJane) && all.contains("removed account (\(kim))"))
        XCTAssertFalse(all.replacingOccurrences(of: "removed account (\(kim))", with: "").replacingOccurrences(of: "'\(kim)'", with: "")
            .contains("account\":\"acct-"), "an account that has a name goes by it")
        XCTAssertTrue(all.contains("no longer exists") && all.contains("directory is missing"))
    }

    func testAnUnreadableAccountListDoesNotStopAToolThatNeedsNone() async throws {
        let box = try Sandbox()
        try box.write(".spillover/profiles.json", "{damaged", mode: 0o600)
        XCTAssertThrowsError(try AppService(env: box.env).allProfiles())
        let (paused, _) = try await tool(tools(box, .act), "pause_delegates", ["action": "pause"])
        XCTAssertEqual(paused["changed"] as? Bool, true)
    }

    /// The answers of moves that went through (which no test can start), shaped by the same step
    /// every answer passes.
    func testAMovesAnswerHidesItsAccountAndTheCLIsDoesNot() throws {
        let box = try Sandbox()
        let jane = try AppService(env: box.env).profiles.create(displayName: "jane.doe@example.com")
        let tools = SpilloverMcpTools(env: box.env, mode: .act, callerFolder: box.home.path, botNames: { [] })
        let shown = try tools.accountIds().shown(jane.id)

        let report = FrontEndCommands.MoveReport(
            outcome: "resumed", notice: "success", message: "The chat continues on jane.doe@example.com.", conversationId: "c1",
            folder: "/p/jane-doe-example-com", targetProfileId: jane.id)
        let moved = McpServer.text(try tools.accountIds().hiding(SpilloverMcpTools.MoveResult(report: report, undo: nil)))
        XCTAssertTrue(moved.contains("\"targetProfileId\":\"\(shown)\""), moved)
        XCTAssertTrue(moved.contains("continues on j***@example.com."), moved)
        XCTAssertTrue(moved.contains("\"folder\":\"/p/jane-doe-example-com\""), "a folder stays usable: \(moved)")
        XCTAssertTrue(try McpServer.encodeJSON(report).contains(jane.id), "the apps read the CLI's answer")

        let record = ConnectionMoveRecord(
            id: "r1", conversationId: "c1", folder: "/p", herdrTerminal: "t1", herdrSocket: nil, space: nil, tab: nil, title: "t",
            claudeOptions: [], herdrSnapshot: nil, account: jane.id, orcaWorkspace: nil, orcaTerminal: nil, forced: false, status: .moved,
            reason: nil, warning: "Profile '\(jane.id)' directory is missing: \(try XCTUnwrap(jane.configDir))", startedAt: Date(), finishedAt: nil)
        let result = SpilloverMcpTools.OrcaMoveResult(exitCode: 0, result: try ConnectCommand.encode(record), undo: nil)
        let toOrca = McpServer.text(try tools.accountIds().hiding(result))
        XCTAssertFalse(toOrca.contains("jane-doe"), toOrca)
        XCTAssertTrue(toOrca.contains(shown))
        XCTAssertFalse(toOrca.range(of: #"T\d\d:\d\d:\d\dZ"#, options: .regularExpression) != nil, "its times are local too: \(toOrca)")
    }

    func testPauseDelegatesStopsRunsAndResumes() async throws {
        let box = try Sandbox()
        let server = tools(box, .act)
        let (paused, _) = try await tool(server, "pause_delegates", ["action": "pause"])
        XCTAssertEqual(paused["changed"] as? Bool, true)
        XCTAssertEqual(paused["undo"] as? String, "pause_delegates action=resume")
        let delegates = Delegates(env: box.env)
        XCTAssertTrue(delegates.isPaused)
        XCTAssertTrue(delegates.state().paused)
        XCTAssertThrowsError(try delegates.delegate(Delegates.Request(task: "x", directory: box.home.path))) {
            XCTAssertEqual($0 as? Delegates.DelegateError, .paused)
        }
        // The CLI's pause (the same function) finds it paused already.
        XCTAssertFalse(try delegates.pause())
        let (resumed, _) = try await tool(server, "pause_delegates", ["action": "resume"])
        XCTAssertEqual(resumed["changed"] as? Bool, true)
        XCTAssertFalse(delegates.isPaused)
        XCTAssertFalse(try delegates.resume())
        let bad = try await call(server, "tools/call", ["name": "pause_delegates", "arguments": ["action": "stop"]])
        XCTAssertEqual(errorMessage(bad)?.code, -32602)
    }

    func testSwitchMcpServerKeepsTheFolderOtherServers() async throws {
        let box = try Sandbox()
        let logins = McpLogins(env: box.env)
        _ = try logins.add(name: "alpha", url: "https://a.example.com/mcp", token: "t1")
        _ = try logins.add(name: "beta", url: "https://b.example.com/mcp", token: "t2")
        let folder = try box.mkdir("proj").path
        let server = tools(box, .act)

        let (off, offText) = try await tool(server, "switch_mcp_server", ["name": "alpha", "on": false, "folder": folder])
        XCTAssertFalse(offText.contains("t1"))
        XCTAssertEqual(off["changed"] as? Bool, true)
        XCTAssertEqual(logins.serverNames(for: folder), ["beta"])
        XCTAssertEqual(off["undo"] as? String, "switch_mcp_server name=alpha on=true folder=\(folder)")
        // The CLI's `mcp folder --only beta` (the same core call) gives the same set.
        let twin = try Sandbox()
        let twinLogins = McpLogins(env: twin.env)
        _ = try twinLogins.add(name: "alpha", url: "https://a.example.com/mcp", token: "t1")
        _ = try twinLogins.add(name: "beta", url: "https://b.example.com/mcp", token: "t2")
        try twinLogins.chooseFolder(try twin.mkdir("proj").path, servers: ["beta"])
        XCTAssertEqual(twinLogins.serverNames(for: twin.home.appendingPathComponent("proj").path), logins.serverNames(for: folder))

        _ = try await tool(server, "switch_mcp_server", ["name": "alpha", "on": true, "folder": folder])
        XCTAssertEqual(logins.serverNames(for: folder), ["alpha", "beta"])
        let (everywhere, _) = try await tool(server, "switch_mcp_server", ["name": "beta", "on": false])
        XCTAssertEqual(everywhere["changed"] as? Bool, true)
        XCTAssertEqual(logins.servers().first { $0.name == "beta" }?.inEveryFolder, false)
        let unknown = try await call(server, "tools/call", ["name": "switch_mcp_server", "arguments": ["name": "ghost", "on": true]])
        XCTAssertEqual(errorMessage(unknown)?.code, -32602)
    }

    func testMoveToolsGoThroughTheCLIsMovePaths() async throws {
        let box = try Sandbox()
        let server = tools(box, .act)
        // No chat with that pid: the same answer as `spillover chats move <pid> --json`.
        let (moved, _) = try await tool(server, "move_chat", ["pid": 999_999])
        let report = try XCTUnwrap(moved["report"] as? [String: Any])
        let cli = try await FrontEndCommands(service: AppService(env: box.env)).moveChat(["999999"])
        XCTAssertEqual(report["outcome"] as? String, cli.outcome)
        XCTAssertEqual(report["message"] as? String, cli.message)
        XCTAssertNil(moved["undo"])

        // Moving into Orca with nothing to move from: what `spillover connect move` prints.
        let (orca, _) = try await tool(server, "move_chat_to_orca", ["terminal": "w1:t1"])
        var lines: [String] = []
        let code = try await ConnectCommand.run(
            verb: "move", target: "w1:t1", options: [:], reset: false, check: false, force: false, json: true,
            connections: Connections(env: box.env), mover: { ChatToOrca(env: box.env) }, moves: ConnectionMoveStore(env: box.env),
            home: box.home.path, line: { lines.append($0) })
        XCTAssertEqual(orca["exitCode"] as? Int, Int(code))
        XCTAssertEqual(orca["result"] as? String, lines.joined(separator: "\n"))
        XCTAssertNotEqual(code, 0)
    }

    // MARK: Act guard

    func testTheActGuardRefusesEveryoneButTheOpsBotsOwnChat() throws {
        struct NoChat: Error, LocalizedError { var errorDescription: String? { "Name the bot with --bot, or run this from the bot's chat." } }
        struct Slow: Error {}
        let setting = OpsBot.Setting(name: "Ops", key: "folder:ops", botId: "id-ops", setAt: Date(), folder: "/b/ops")
        func check(
            bot: String? = "Ops", setting: OpsBot.Setting?, caller: () throws -> String = { "Ops" }, id: () throws -> String = { "id-ops" }
        ) -> ActGuard.Refusal? {
            // The slow lookup is never made for a setting with an id.
            ActGuard.check(bot: bot, setting: setting, callingBot: caller, idOfBot: { _ in try id() }, keyOfBot: { _ in throw Slow() }, limit: { nil })
        }

        XCTAssertNil(check(setting: setting))
        XCTAssertEqual(check(setting: nil), .noOpsBot)
        XCTAssertEqual(check(bot: nil, setting: setting), .noBotGiven)
        XCTAssertEqual(check(bot: "Helper", setting: setting), .notTheOpsBot(given: "Helper", opsBot: "Ops"))
        // A config copied into another bot's tools, naming the ops bot: Orca says the chat is that other bot's.
        XCTAssertEqual(check(setting: setting, caller: { "Helper" }), .otherBot)
        // Run outside any bot's chat (a terminal, a script): Orca cannot name a bot.
        guard case .orcaCannotConfirm(let why)? = check(setting: setting, caller: { throw NoChat() }) else { return XCTFail() }
        XCTAssertTrue(why.contains("run this from the bot"))
        // Orca not answering at all.
        XCTAssertEqual(check(setting: setting, id: { throw Orca.Failure.notFound }), .orcaCannotConfirm(ActGuard.reason(Orca.Failure.notFound)))
        // A new bot given the old one's name is not the ops bot that was set.
        XCTAssertEqual(check(setting: setting, id: { "id-new" }), .opsBotChanged)
        // Set in another case than Orca has the name in.
        let typed = OpsBot.Setting(name: "ops", key: "folder:ops", botId: "id-ops", setAt: Date(), folder: "/b/ops")
        XCTAssertNil(check(bot: "ops", setting: typed))
    }

    /// Set before ids were kept: the key decides once, and only a confirmed key gets the id kept.
    func testAnOpsBotSetWithoutAnIdIsConfirmedByItsKeyOnce() throws {
        let box = try Sandbox()
        let ops = OpsBot(env: box.env)
        try ops.set(name: "Ops", key: "folder:ops", folder: nil)
        func check(key: String) -> ActGuard.Refusal? {
            ActGuard.check(
                bot: "Ops", setting: ops.current(), callingBot: { "Ops" }, idOfBot: { _ in "id-ops" }, keyOfBot: { _ in key },
                remember: { try? ops.remember(botId: $0, for: $1) }, limit: { nil })
        }
        XCTAssertEqual(check(key: "folder:new"), .opsBotChanged)
        XCTAssertNil(ops.current()?.botId)
        XCTAssertNil(check(key: "folder:ops"))
        XCTAssertEqual(ops.current()?.botId, "id-ops")
        XCTAssertNil(check(key: "not asked for any more"))
        // Another bot was set while the first was being confirmed: it does not get the first one's id.
        let old = try XCTUnwrap(ops.current())
        try ops.set(name: "Second", key: "k2", folder: nil)
        try ops.remember(botId: "id-ops", for: old)
        XCTAssertNil(ops.current()?.botId)
    }

    /// Fake `orca-ide`: `bot chats --json` answers for the calling chat only when it carries a
    /// session id (`FAKE_SESSION_BOT` names its bot). `bot tools` gives a bot's key, or, with
    /// `FAKE_TOOLS_BUSY`, fails as Orca does when the Claude it tries the tools with is slow to end.
    static let fakeOrca = """
        #!/bin/sh
        echo "$*" >> "$ORCA_LOG"
        [ -n "$ORCA_AGENT_SESSION_ID$ORCA_BOT_TOOLS_TOKEN" ] && echo "caller-env" >> "$ORCA_LOG"
        if [ "$1 $2" = "bot tools" ]; then
          if [ -n "$FAKE_TOOLS_BUSY" ]; then
            echo '{"ok":false,"error":{"code":"x","message":"Claude Code tool check is still closing. Try again once it stops."}}'; exit 1
          fi
          case "$5" in
            Ops) echo '{"ok":true,"result":{"own":[],"hostMcpWorkspaceKey":"folder:ops"}}' ;;
            Helper) echo '{"ok":true,"result":{"own":[],"hostMcpWorkspaceKey":"folder:helper"}}' ;;
            *) echo '{"ok":false,"error":{"code":"invalid_argument","message":"No bot named that"}}'; exit 1 ;;
          esac
          exit 0
        fi
        if [ "$1 $2" = "bot list" ]; then
          echo '{"ok":true,"result":{"bots":[{"id":"id-ops","name":"Ops"},{"id":"id-helper","name":"Helper"},{"id":"1","name":"Twin"},{"id":"2","name":"twin"}]}}'
          exit 0
        fi
        if [ "$1 $2" = "bot chats" ]; then
          if [ -n "$ORCA_AGENT_SESSION_ID" ]; then
            echo "{\\"ok\\":true,\\"result\\":{\\"bot\\":\\"$FAKE_SESSION_BOT\\",\\"chats\\":[]}}"
          else
            echo '{"ok":false,"error":{"code":"invalid_argument","message":"Name the bot with --bot, or run this from the bot’s chat."}}'; exit 1
          fi
          exit 0
        fi
        exit 1
        """

    /// A home with the fake `orca-ide` on PATH, as the chat `session` (nil: outside any chat).
    private func orcaBox(session: String?, sessionBot: String = "Ops", toolsBusy: Bool = false) throws -> (box: Sandbox, env: SBEnvironment) {
        let box = try Sandbox()
        try box.write("tools/orca-ide", Self.fakeOrca, mode: 0o755)
        var vars = [
            "PATH": box.home.appendingPathComponent("tools").path + ":/usr/bin:/bin",
            "ORCA_LOG": box.root.appendingPathComponent("orca.log").path, "FAKE_SESSION_BOT": sessionBot,
        ]
        if toolsBusy { vars["FAKE_TOOLS_BUSY"] = "1" }
        if let session {
            vars["ORCA_AGENT_SESSION_ID"] = session
            vars["ORCA_AGENT_SESSION_SPAWN_TOKEN"] = "spawn-secret"
            vars["ORCA_BOT_TOOLS_TOKEN"] = "tools-secret"
        }
        return (box, SBEnvironment(home: box.home, processEnv: vars, caseInsensitivePaths: false))
    }

    func testOrcaNamesTheCallingChatsBotFromItsSessionOnly() throws {
        let inOps = try orcaBox(session: "s1")
        let orca = Orca(env: inOps.env)
        XCTAssertEqual(try orca.callingBot(), "Ops")
        XCTAssertEqual(try orca.botKey(named: "Helper"), "folder:helper")
        XCTAssertEqual(try orca.botId(named: "helper"), "id-helper")
        XCTAssertThrowsError(try orca.botId(named: "Nobody"))
        XCTAssertThrowsError(try orca.botId(named: "Twin"), "a chat of either would be named the same")
        let log = inOps.box.read(inOps.box.root.appendingPathComponent("orca.log"))
        // The named lookups are made as an outside caller: the chat's session is not passed on.
        XCTAssertEqual(log.components(separatedBy: "caller-env").count - 1, 1)
        XCTAssertTrue(log.contains("bot tools --json --bot Helper"))

        let noChat = try orcaBox(session: nil)
        XCTAssertThrowsError(try Orca(env: noChat.env).callingBot())
        XCTAssertNil(Orca.parseCallingBot(#"{"ok":false,"result":{"bot":"x"}}"#))
        XCTAssertNil(Orca.parseCallingBot(#"{"ok":true,"result":{"chats":[]}}"#))
        XCTAssertNil(Orca.parseBotKey(#"{"ok":false,"result":{"hostMcpWorkspaceKey":"x"}}"#))
        XCTAssertNil(Orca.parseBotKey("not json"))
        XCTAssertEqual(Orca.parseBotKey(#"{"ok":true,"result":{"hostMcpWorkspaceKey":"folder:a"}}"#), "folder:a")
    }

    func testTheGuardWithOrcasAnswersCopiedConfigsAndNoIdentity() throws {
        func refusal(_ home: (box: Sandbox, env: SBEnvironment), bot: String?) -> ActGuard.Refusal? {
            let orca = Orca(env: home.env)
            return ActGuard.check(
                bot: bot, setting: OpsBot(env: home.env).current(), callingBot: { try orca.callingBot() },
                idOfBot: { try orca.botId(named: $0) }, keyOfBot: { try orca.botKey(named: $0) }, limit: { nil })
        }
        // The ops bot's own chat.
        let ops = try orcaBox(session: "s1")
        XCTAssertEqual(refusal(ops, bot: "Ops"), .noOpsBot)
        _ = try OpsBot(env: ops.env).set(name: "Ops", key: try Orca(env: ops.env).botKey(named: "Ops"), folder: nil)
        XCTAssertNil(refusal(ops, bot: "Ops"))
        XCTAssertEqual(refusal(ops, bot: "Helper"), .notTheOpsBot(given: "Helper", opsBot: "Ops"))
        XCTAssertEqual(refusal(ops, bot: nil), .noBotGiven)

        // Orca can't try the bot's tools just now (a busy computer): the server starts all the same.
        let busy = try orcaBox(session: "s1", toolsBusy: true)
        _ = try OpsBot(env: busy.env).set(name: "Ops", key: "folder:ops", botId: "id-ops", folder: nil)
        XCTAssertNil(refusal(busy, bot: "Ops"))
        XCTAssertFalse(busy.box.read(busy.box.root.appendingPathComponent("orca.log")).contains("bot tools"))

        // The same line copied into the Helper bot's tools.
        let copied = try orcaBox(session: "s2", sessionBot: "Helper")
        _ = try OpsBot(env: copied.env).set(name: "Ops", key: "folder:ops", folder: nil)
        XCTAssertEqual(refusal(copied, bot: "Ops"), .otherBot)

        // Run from a terminal, outside any bot's chat.
        let outside = try orcaBox(session: nil)
        _ = try OpsBot(env: outside.env).set(name: "Ops", key: "folder:ops", folder: nil)
        guard case .orcaCannotConfirm(let why)? = refusal(outside, bot: "Ops") else { return XCTFail() }
        XCTAssertEqual(why, "orca-ide: Name the bot with --bot, or run this from the bot’s chat.")
        // No token value ever shows in a refusal.
        for r in [refusal(copied, bot: "Ops"), refusal(outside, bot: "Ops")] {
            XCTAssertFalse((r?.localizedDescription ?? "").contains("secret"))
        }
        XCTAssertEqual(
            OpsBot.addCommand(spillover: "/opt/sp/spillover", bot: "Ops Bot"),
            #"orca bot tools add '/opt/sp/spillover mcp-server --act --bot '\''Ops Bot'\''' --name spillover-ops --bot 'Ops Bot'"#)
    }

    func testOrcasErrorsAreShownInItsOwnWords() {
        let long = String(repeating: "word ", count: 30) + "end."
        let pretty = "{\n  \"id\": \"1\",\n  \"ok\": false,\n  \"error\": {\n    \"code\": \"x\",\n    \"message\": \"\(long)\"\n  }\n}\n"
        XCTAssertEqual(Orca.why(stdout: pretty, stderr: ""), long)
        XCTAssertEqual(ActGuard.reason(Orca.Failure.failed(long)), "orca-ide: " + long, "not cut off")
        XCTAssertEqual(Orca.why(stdout: pretty, stderr: "a warning\n"), long)
        XCTAssertEqual(Orca.why(stdout: "", stderr: "note\n" + pretty), long)
        XCTAssertEqual(Orca.why(stdout: #"{"ok":false,"error":"no such bot"}"#, stderr: ""), "no such bot")
        // JSON without a message, or cut off, is never shown.
        for json in [#"{"ok":false}"#, #"{"ok":false,"error":{"code":"x"}}"#, #"{ "id": "1", "ok"#] {
            XCTAssertEqual(Orca.why(stdout: json, stderr: ""), "Orca gave no reason")
        }
        XCTAssertEqual(Orca.why(stdout: "", stderr: "connection refused\n"), "connection refused")
        XCTAssertNil(Orca.why(stdout: " ", stderr: ""))
        let secret = "sk-ant-" + String(repeating: "a", count: 20)
        XCTAssertEqual(Orca.why(stdout: #"{"error":{"message":"bad \#(secret)"}}"#, stderr: ""), "bad [redacted]")
    }

    // MARK: Installing the read-only server

    func testInstallPutsTheReadOnlyServerInEveryChatsSharedConfig() throws {
        let box = try Sandbox(processEnv: ["PATH": "/usr/bin", "SPILLOVER_REAL_CLAUDE": "/usr/bin/true"])
        let env = box.env
        let logins = McpLogins(env: env)
        XCTAssertNil(logins.chatConfig())
        XCTAssertTrue(try logins.installOwnServer(command: "/opt/sp/bin/spillover"))
        XCTAssertFalse(try logins.installOwnServer(command: "/opt/sp/bin/spillover"))
        let config = try XCTUnwrap(logins.chatConfig(for: try box.mkdir("p").path))
        XCTAssertEqual(config, logins.configFile)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any])
        let entry = try XCTUnwrap((json["mcpServers"] as? [String: Any])?["spillover"] as? [String: Any])
        XCTAssertEqual(entry["command"] as? String, "/opt/sp/bin/spillover")
        XCTAssertEqual(entry["args"] as? [String], ["mcp-server"])
        XCTAssertEqual(StateReport.build(env: box.env, sessions: []).mcpServer, .init(installed: true, opsBot: nil))

        // Every chat's launch gets it, alongside a folder with servers of its own.
        let project = try box.mkdir("p2")
        guard case .exec(let plan, _) = LaunchPlanner(env: env).plan(
            LaunchRequest(mode: .shellShim, cwd: project.path, args: [], environment: env.processEnv))
        else { return XCTFail() }
        XCTAssertTrue(plan.extraArgs.contains("--mcp-config=\(logins.configFile.path)"))
        _ = try logins.add(name: "alpha", url: "https://a.example.com/mcp", token: "t")
        try logins.chooseFolder(project.path, servers: [])
        let own = try XCTUnwrap(logins.chatConfig(for: project.path))
        let folderJSON = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: own)) as? [String: Any])
        XCTAssertEqual((folderJSON["mcpServers"] as? [String: Any])?.keys.sorted(), ["spillover"])

        // Its name is taken while it is installed; relative commands are refused.
        XCTAssertThrowsError(try logins.add(name: "spillover", url: "https://s.example.com/mcp", token: "t"))
        XCTAssertThrowsError(try logins.installOwnServer(command: "spillover"))
        XCTAssertTrue(try logins.removeOwnServer())
        XCTAssertFalse(try logins.removeOwnServer())
        let after = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: logins.configFile)) as? [String: Any])
        XCTAssertNil((after["mcpServers"] as? [String: Any])?["spillover"])
    }
}
