import Foundation

/// The tools `spillover mcp-server` offers. Each one calls the core functions the CLI's commands
/// use and only shapes their answer: `FrontEndCommands.state` and `.usage` (`spillover state
/// --json`, `spillover usage --json`), `Resolver.explain` (`route which`), the launch log and
/// move records, the delegate ledger (`delegate usage`); and for act tools
/// `FrontEndCommands.moveChat` (`chats move`), `ConnectCommand.run` (`connect move`),
/// `AppService.assign`/`unassign` (`route set`/`unset`), `Delegates.pause`/`resume`
/// (`delegate pause`/`resume`) and `McpLogins.setEverywhere`/`setFolder` (`mcp everywhere`,
/// `mcp folder`). There are no sign-in, account removal, key or secret tools.
public struct SpilloverMcpTools {
    public enum Mode: String, Sendable { case readOnly = "read-only", act }

    let env: SBEnvironment
    let mode: Mode
    /// The folder the calling chat runs in (the server's working folder, as Claude starts it).
    let callerFolder: String
    let now: () -> Date
    /// Bot names, from Orca (`orca-ide bot list`); empty when Orca does not answer.
    let botNames: () -> [String]
    /// The zone every time is shown in.
    let zone: TimeZone
    let computer: () -> Computer
    /// For asking whether the gateway answers.
    let runner: CommandRunning

    public init(
        env: SBEnvironment, mode: Mode, callerFolder: String? = nil, now: @escaping () -> Date = Date.init,
        botNames: (() -> [String])? = nil, zone: TimeZone = .current, computer: @escaping () -> Computer = Computer.current,
        runner: CommandRunning = SystemCommandRunner()
    ) {
        self.env = env
        self.mode = mode
        self.callerFolder = callerFolder ?? Self.workingFolder(pwd: env.processEnv["PWD"])
        self.now = now
        self.botNames = botNames ?? { ((try? Orca(env: env).bots()) ?? []).map(\.name) }
        self.zone = zone
        self.computer = computer
        self.runner = runner
    }

    /// This process's working folder. `pwd` only chooses how it is written (through a link, say):
    /// whoever starts a chat can set the working folder and leave PWD at another one, as Orca does.
    static func workingFolder(pwd: String?) -> String {
        let real = FileManager.default.currentDirectoryPath
        guard let pwd, pwd.hasPrefix("/"),
            let named = PathNormalizer.normalize(pwd, caseInsensitive: false),
            named == PathNormalizer.normalize(real, caseInsensitive: false)
        else { return real }
        return pwd
    }

    var service: AppService { AppService(env: env) }
    var frontEnd: FrontEndCommands { FrontEndCommands(service: service) }
    /// The accounts and the key that hides their ids. Fails rather than show ids unhidden.
    func accountIds() throws -> Insights.AccountIds { try accountIds(try service.allProfiles()) }

    private func accountIds(_ profiles: [Profile]) throws -> Insights.AccountIds {
        let routed = ((try? service.routes.routes()) ?? []).flatMap { [$0.profileId] + ($0.accounts ?? []) }.filter { $0 != Profile.autoID }
        return Insights.AccountIds(
            profiles: profiles, removed: Array(Set(routed.filter { id in !profiles.contains { $0.id == id } })),
            key: try Insights.AccountIds.key(home: env.home))
    }

    /// A tool's failure as its caller reads it.
    struct ToolFailure: Error, LocalizedError { let errorDescription: String? }

    /// The tool with its answers and errors hiding account ids and emails (`AccountIds.hiding`).
    private func hidingAccounts(_ tool: McpServer.Tool) -> McpServer.Tool {
        McpServer.Tool(name: tool.name, description: tool.description, inputSchema: tool.inputSchema) { raw in
            // Taken before the call: it may change a route that names a removed account.
            // A tool that needs the accounts fails by itself when their list can't be read.
            let ids = try accountIds((try? service.allProfiles()) ?? [])
            do {
                return try ids.hiding(await tool.call(raw), zone: zone)
            } catch let bad as McpServer.BadInput {
                throw bad
            } catch {
                throw ToolFailure(errorDescription: ids.hiding(
                    text: (error as? LocalizedError)?.errorDescription ?? String(describing: error), zone: zone))
            }
        }
    }
    /// Where Orca keeps its bots' folders.
    var botsRoot: URL { env.home.appendingPathComponent(".orca/bots", isDirectory: true) }

    public static let instructions = """
        Spillover runs Claude Code on several accounts and moves chats between them. These tools \
        report which account a folder uses and which computer and system this is, what is left on \
        each account's limits and when it runs out, usage per account and per Orca bot, the moves \
        and resumes Spillover made, whether delegating to other models is on and which folders use \
        it, and what it saved. Accounts go by name and times are this computer's local time. They \
        never show chat text, keys or tokens.
        """

    public func server(version: String) -> McpServer {
        McpServer(name: "spillover", version: version, instructions: Self.instructions, tools: tools())
    }

    public func tools() -> [McpServer.Tool] {
        var list = [where_am_i(), usage(), forecast(), timeline(), delegates_status(), delegate_spend()]
        if mode == .act { list += [move_chat(), move_chat_to_orca(), set_folder_account(), pause_delegates(), switch_mcp_server()] }
        return list.map(hidingAccounts)
    }

    // MARK: Read tools

    static func schema(_ properties: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        var s: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
        if !required.isEmpty { s["required"] = required }
        return s
    }

    func where_am_i() -> McpServer.Tool {
        McpServer.Tool(
            name: "where_am_i",
            description: "Which computer and system this is (its name, Linux or macOS, and the version), and which Spillover account a folder's chats run on (default: the calling chat's folder), why, which accounts Auto is limited to there and what is wrong with them, how much is left on that account's limits and when they reset, what model the folder is set to run on, and the chats running there.",
            inputSchema: Self.schema(["folder": ["type": "string", "description": "An absolute folder path. Leave out for the calling chat's folder."]])
        ) { raw in
            let args = McpArguments(raw)
            try args.only(["folder"])
            let folder = try args.string("folder") ?? callerFolder
            guard folder.hasPrefix("/") else { throw McpServer.BadInput("folder must be an absolute path") }
            let ids = try accountIds()
            let resolver = Resolver(env: env, name: ids.shown)
            let explained = resolver.explain(cwd: folder, record: false)
            let routes = (try? service.routes.routes()) ?? []
            let resolved = StateReport.resolved(explained.resolution, routes: routes, viaMainRepository: explained.viaMainRepository)
            return Insights.here(
                computer: computer(), folder: folder, resolved: resolved, runsOn: FolderModels(env: env).report(for: folder, at: now()),
                report: frontEnd.state(now: now()), ids: ids, now: now(), autoAccounts: resolver.autoAccounts(cwd: folder, now: now()))
        }
    }

    func usage() -> McpServer.Tool {
        McpServer.Tool(
            name: "usage",
            description: "Token use per Spillover account and per Orca bot (a bot's chats run in its folder) over the last days, from the local Claude Code session logs.",
            inputSchema: Self.schema(["days": ["type": "integer", "minimum": 1, "maximum": 90, "description": "How many days back, 1-90 (default 7)."]])
        ) { raw in
            let args = McpArguments(raw)
            try args.only(["days"])
            let days = try args.int("days", in: 1...90) ?? 7
            let summaries = try frontEnd.usage(days: days, now: now())
            let bots = Insights.botFolders(root: botsRoot, names: botNames())
            let resolver = Resolver(env: env)
            return Insights.usage(summaries, days: days, ids: try accountIds(), bots: bots) { folder in
                switch resolver.explain(cwd: folder, record: false).resolution {
                case .routed(let p, _): return p.id
                case .unrouted: return Profile.defaultID
                case .refused: return nil
                }
            }
        }
    }

    func forecast() -> McpServer.Tool {
        McpServer.Tool(
            name: "limit_forecast",
            description: "Per account and limit window: percent used and left, the burn rate, when the limit is reached at that rate (or what is used at the reset), and when it resets. The answer says how it is computed.",
            inputSchema: Self.schema()
        ) { raw in
            try McpArguments(raw).only([])
            return Insights.forecast(frontEnd.state(now: now()), ids: try accountIds(), now: now())
        }
    }

    func timeline() -> McpServer.Tool {
        McpServer.Tool(
            name: "moves_timeline",
            description: "Chats Spillover moved between accounts or into Orca, chats stopped at a limit, resumes, and chats refused at a cap: newest first, with folder, accounts and outcome (no chat text).",
            inputSchema: Self.schema([
                "limit": ["type": "integer", "minimum": 1, "maximum": 500, "description": "Most events to return (default 50)."],
                "since": ["type": "string", "description": "Only events at or after this time, as the answers write it (2026-12-16 19:33 +03), or this date (2026-12-16)."],
            ])
        ) { raw in
            let args = McpArguments(raw)
            try args.only(["limit", "since"])
            let limit = try args.int("limit", in: 1...500) ?? 50
            let since = try args.string("since").map { text -> Date in
                guard let d = LocalTime.date(text, zone: zone) else {
                    throw McpServer.BadInput("since must be a time like 2026-12-16 19:33 +03 (or ISO 8601) or a YYYY-MM-DD date")
                }
                return d
            }
            let moves = ConnectionMoveStore(env: env)
            return Insights.timeline(
                launchLog: LaunchLog(env: env).tail(5000), stopped: frontEnd.state(now: now()).stoppedChats, orcaMoves: moves.all(),
                since: since, limit: limit, ids: try accountIds())
        }
    }

    func delegates_status() -> McpServer.Tool {
        McpServer.Tool(
            name: "delegates_status",
            description: "Are delegates on, and for which folders? Says whether delegating is running or paused, which of the owner's Claude accounts are switched on for delegated runs (by name, with cap, limit left and whether a run could go there now), whether the delegate gateway is up and answering, and which folders have a model or a delegate tier (quick, standard, heavy) set, and what each is. It only looks: it starts, stops and changes nothing.",
            inputSchema: Self.schema()
        ) { raw in
            try McpArguments(raw).only([])
            let delegates = Delegates(env: env, runner: runner), models = FolderModels(env: env)
            let ids = try accountIds()
            return Insights.delegatesNow(
                paused: delegates.isPaused, gateway: delegates.gatewayStatus(),
                folders: models.all().map { ($0, models.report(for: $0.folder, at: now())) }, problem: models.problem,
                accounts: Insights.claudeAccountsNow(Delegates.ClaudeAccounts(env: env).statuses(now: now()), name: ids.shown))
        }
    }

    func delegate_spend() -> McpServer.Tool {
        McpServer.Tool(
            name: "delegate_spend",
            description: "How much work was delegated to other models through Spillover's gateway (tokens the Claude plan did not spend): calls and tokens, split into the day window and the night window, per model; and the runs that went to the owner's own Claude accounts instead, per account name.",
            inputSchema: Self.schema(["days": ["type": "integer", "minimum": 1, "maximum": 90, "description": "How many days back, 1-90 (default 7)."]])
        ) { raw in
            let args = McpArguments(raw)
            try args.only(["days"])
            let days = try args.int("days", in: 1...90) ?? 7
            let delegates = Delegates(env: env)
            let config = delegates.config()
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let today = calendar.startOfDay(for: now())
            let since = calendar.date(byAdding: .day, value: 1 - days, to: today) ?? today
            var spend = Insights.spend(
                ledger: delegates.readLedgerTail(maxBytes: 64 << 20), since: since, nightStart: config.nightStart, nightEnd: config.nightEnd,
                timeZone: zone)
            let ids = try accountIds()
            spend.claudeAccounts = Insights.accountRuns(
                Delegates.ClaudeAccounts(env: env).runs(since: Delegates.day(since, timeZone: zone)), name: ids.shown)
            return spend
        }
    }

    // MARK: Act tools

    /// What an act tool changed, and how to put it back.
    public struct Change: Encodable, Equatable, Sendable {
        public let changed: Bool
        public let summary: String
        public let undo: String?
        public var detail: [String: String]? = nil
    }

    func move_chat() -> McpServer.Tool {
        McpServer.Tool(
            name: "move_chat",
            description: "Move a running Claude chat (by pid, from where_am_i) to the account its folder now uses: it waits for the chat's turn to end, then continues it there. Change the folder's account first with set_folder_account to move it elsewhere.",
            inputSchema: Self.schema([
                "pid": ["type": "integer", "minimum": 1, "description": "The chat's process id."],
                "confirmed": ["type": "boolean", "description": "The owner accepted moving it to an organization account."],
            ], required: ["pid"])
        ) { raw in
            let args = McpArguments(raw)
            try args.only(["pid", "confirmed"])
            guard let pid = try args.int("pid", in: 1...Int(Int32.max)) else { throw McpServer.BadInput("pid is required") }
            let report = try await frontEnd.moveChat([String(pid)] + (try args.bool("confirmed") == true ? ["--confirmed"] : []))
            let moved = ["done", "resumed", "workStopped", "needsYou"].contains(report.outcome)
            let undo = moved
                ? "Set the folder back with set_folder_account, then move_chat again with the chat's new pid."
                : nil
            return MoveResult(report: report, undo: undo)
        }
    }

    struct MoveResult: Encodable {
        let report: FrontEndCommands.MoveReport
        let undo: String?
    }

    func move_chat_to_orca() -> McpServer.Tool {
        McpServer.Tool(
            name: "move_chat_to_orca",
            description: "Move a Claude chat running in a Herdr terminal into Orca (the same move as `spillover connect move`). It refuses when the chat is busy unless force is set.",
            inputSchema: Self.schema([
                "terminal": ["type": "string", "description": "The Herdr terminal, as `spillover connect herdr --check` lists it."],
                "force": ["type": "boolean", "description": "Move even while the chat is busy."],
            ], required: ["terminal"])
        ) { raw in
            let args = McpArguments(raw)
            try args.only(["terminal", "force"])
            let terminal = try args.required("terminal")
            var lines: [String] = []
            let code = try await ConnectCommand.run(
                verb: "move", target: terminal, options: [:], reset: false, check: false, force: try args.bool("force") ?? false,
                json: true, connections: Connections(env: env), mover: { ChatToOrca(env: env) }, moves: ConnectionMoveStore(env: env),
                home: env.home.path, line: { lines.append($0) })
            return OrcaMoveResult(
                exitCode: code, result: lines.joined(separator: "\n"),
                undo: code == 0 ? "Close the chat in Orca, then continue it in Herdr with claude --resume <its conversation id> in that folder." : nil)
        }
    }

    struct OrcaMoveResult: Encodable {
        let exitCode: Int32
        /// `connect move --json`'s answer, as it printed it.
        let result: String
        let undo: String?
    }

    func set_folder_account() -> McpServer.Tool {
        McpServer.Tool(
            name: "set_folder_account",
            description: "Choose the account a folder's new chats start on (an account by its name, auto, or none to follow parent folders and the default). With auto, accounts limits Auto to some accounts there; without it a limit the folder has stays. Running chats keep theirs until moved.",
            inputSchema: Self.schema([
                "folder": ["type": "string", "description": "Absolute folder path."],
                "account": ["type": "string", "description": "The account's name, as the other tools show it; or auto, or none."],
                "accounts": [
                    "type": "array", "items": ["type": "string"], "minItems": 1,
                    "description": "Only with account auto: the names of the only accounts Auto may use in this folder, or [\"all\"] for every account.",
                ],
            ], required: ["folder", "account"])
        ) { raw in
            let args = McpArguments(raw)
            try args.only(["folder", "account", "accounts"])
            let folder = try args.required("folder")
            guard folder.hasPrefix("/") else { throw McpServer.BadInput("folder must be an absolute path") }
            let ids = try accountIds()
            let given = try args.required("account")
            let account = given == "none" ? given : try ids.id(given: given)
            let accounts = try chosen(try args.strings("accounts"), account: account, ids: ids)
            let store = service.routes
            let key = McpLogins.place(folder, env: env).key
            let onFolder = { try store.routes().first { McpLogins.place($0.folder, env: env).key == key } }
            let before = try onFolder(), choice = try store.choice(on: folder), above = try store.limitAbove(folder)
            let start = try store.autoChoice(for: folder)
            // Chosen accounts that wait for the folder to be on auto again.
            func waiting(_ accounts: [String]?) -> String {
                guard let accounts, !accounts.isEmpty else { return "" }
                return " Back on auto, it uses only \(accounts.map(ids.shown).joined(separator: ", ")) again."
            }
            if account == "none" {
                guard before != nil else { return Change(changed: false, summary: "\(folder) had no account of its own.\(waiting(choice))", undo: nil) }
                try service.unassign(folder: folder)
            } else {
                if let before, before.profileId == account, Self.sameChoice(before, accounts) {
                    return Change(changed: false, summary: "\(folder) already uses \(Self.described(before, ids)).\(inPlay(folder, before, ids))", undo: nil)
                }
                _ = try service.assign(folder: folder, to: account, accounts: accounts)
            }
            let after = try onFolder()
            let was = before.map { Self.described($0, ids) } ?? "none"
            let now = after.map { Self.described($0, ids) } ?? "none"
            var summary: String
            switch account {
            case "none": summary = "\(folder) has no account of its own now (it had \(was)). \(followed(by: folder, ids))\(waiting(choice))"
            case Profile.autoID:
                summary = "\(folder): \(was) → \(now). Spillover picks the account for new chats there.\(after.map { inPlay(folder, $0, ids) } ?? "")"
                if accounts == .keep, let start { summary += " \(start.note) With accounts=[\"all\"] it may use every account." }
            default:
                summary = "\(folder): \(was) → \(now). New chats there start on it.\(waiting(after?.accounts))"
            }
            if account != "none", let copies = start?.copiesNote, after?.accounts.map(Set.init) != choice.map(Set.init) { summary += " \(copies)" }
            return Change(
                changed: true, summary: summary, undo: Self.undo(folder: folder, before: before, choice: choice, choiceNow: try store.choice(on: folder), limitedAbove: above != nil, ids: ids),
                detail: ["before": was, "after": now])
        }
    }

    /// The `accounts` argument: names (or `["all"]`) for a folder on Auto; left out, the folder's
    /// own choice stays.
    private func chosen(_ given: [String]?, account: String, ids: Insights.AccountIds) throws -> AutoAccountsChange {
        guard let given else { return .keep }
        guard account == Profile.autoID else { throw McpServer.BadInput("accounts only goes with account auto") }
        guard !given.isEmpty else { throw McpServer.BadInput("accounts must name at least one account, or [\"all\"] for every account") }
        if given == ["all"] { return .all }
        return .only(try given.map { name in
            let id = try ids.id(given: name)
            guard id != Profile.autoID else { throw McpServer.BadInput("accounts takes account names, not auto") }
            return id
        })
    }

    private static func sameChoice(_ route: Route, _ change: AutoAccountsChange) -> Bool {
        switch change {
        case .keep: return true
        case .all: return route.autoAccounts == nil
        case .only(let ids): return route.autoAccounts.map(Set.init) == Set(ids)
        }
    }

    /// A route's account in words, with the accounts its Auto is limited to.
    private static func described(_ route: Route, _ ids: Insights.AccountIds) -> String {
        guard let chosen = route.autoAccounts else { return ids.shown(route.profileId) }
        return "auto, only \(chosen.map(ids.shown).joined(separator: ", "))"
    }

    /// Which accounts Auto may use in the folder, and what is wrong with them.
    private func inPlay(_ folder: String, _ route: Route, _ ids: Insights.AccountIds) -> String {
        guard route.profileId == Profile.autoID else { return "" }
        guard route.autoAccounts != nil else { return " Auto may use every account." }
        guard let limit = Resolver(env: env, name: ids.shown).autoAccounts(cwd: route.folder, now: now()) else {
            return " Auto uses no other account there. Spillover can't read its Auto settings or accounts, so Claude does not start there until that is fixed: see `spillover doctor`."
        }
        return ([" Auto uses no other account there."] + limit.notes).joined(separator: " ")
    }

    /// The call (or two) that puts back the folder's account and the accounts chosen for its Auto,
    /// which it can also have while it is on one account or none. Nil when no call can: they were
    /// removed since.
    private static func undo(
        folder: String, before: Route?, choice: [String]?, choiceNow: [String]?, limitedAbove: Bool, ids: Insights.AccountIds
    ) -> String? {
        let call = "set_folder_account folder=\(folder) account="
        let exists = { (id: String) in ids.profiles.contains { $0.id == id } }
        let left = choice?.filter(exists)
        let list = left.map { $0.map(ids.shown) } ?? ["all"]
        let limited = list.isEmpty ? nil : call + "auto accounts=[\(list.map { "\"\($0)\"" }.joined(separator: ","))]"
        let unchanged = choice == choiceNow
        if let before, before.profileId == Profile.autoID {
            // Plain auto takes the folder's choice as it is, else the one of the folder above.
            if unchanged, choice == nil ? !limitedAbove : left != choice { return call + "auto" }
            return limited
        }
        if let before, !exists(before.profileId) { return nil }
        let account = call + (before.map { "\"\(ids.shown($0.profileId))\"" } ?? "none")
        guard !unchanged, let limited else { return account }
        return "\(limited), then \(account)"
    }

    /// What new chats in a folder without an account of its own start on.
    private func followed(by folder: String, _ ids: Insights.AccountIds) -> String {
        let resolver = Resolver(env: env, name: ids.shown)
        let explained = resolver.explain(cwd: folder, record: false)
        let r = StateReport.resolved(
            explained.resolution, routes: (try? service.routes.routes()) ?? [], viaMainRepository: explained.viaMainRepository)
        guard let id = r.profileId else {
            return r.message.map { "New chats there can't start: \($0)" } ?? "New chats there use the default account."
        }
        let limit = resolver.autoAccounts(cwd: folder).map { ", only \($0.accounts.map(\.name).joined(separator: ", "))" } ?? ""
        let account = r.auto ? "auto\(limit), now \(ids.shown(id))" : ids.shown(id)
        if r.fromUnassignedChoice { return "New chats there start on the account for folders without one: \(account)." }
        return "New chats there follow \(r.via ?? "a parent folder"): \(account)."
    }

    func pause_delegates() -> McpServer.Tool {
        McpServer.Tool(
            name: "pause_delegates",
            description: "Pause or resume delegating to other models (spillover delegate pause/resume). Paused, every delegated run is refused; the gateway and settings stay as they are.",
            inputSchema: Self.schema(["action": ["type": "string", "enum": ["pause", "resume"]]], required: ["action"])
        ) { raw in
            let args = McpArguments(raw)
            try args.only(["action"])
            guard let action = try args.choice("action", ["pause", "resume"]) else { throw McpServer.BadInput("action is required") }
            let delegates = Delegates(env: env)
            if action == "pause" {
                let changed = try delegates.pause(now: now())
                return Change(changed: changed, summary: changed ? "Delegating is paused." : "Delegating was already paused.",
                    undo: changed ? "pause_delegates action=resume" : nil)
            }
            let changed = try delegates.resume()
            return Change(changed: changed, summary: changed ? "Delegating runs again." : "Delegating was not paused.",
                undo: changed ? "pause_delegates action=pause" : nil)
        }
    }

    func switch_mcp_server() -> McpServer.Tool {
        McpServer.Tool(
            name: "switch_mcp_server",
            description: "Turn one of Spillover's shared MCP servers on or off: for every folder, or for one folder (and below). Chats started afterwards get the change.",
            inputSchema: Self.schema([
                "name": ["type": "string", "description": "The server's name, as Spillover lists it."],
                "on": ["type": "boolean"],
                "folder": ["type": "string", "description": "Absolute folder path; leave out for every folder."],
            ], required: ["name", "on"])
        ) { raw in
            let args = McpArguments(raw)
            try args.only(["name", "on", "folder"])
            let name = try args.required("name")
            guard let on = try args.bool("on") else { throw McpServer.BadInput("on is required") }
            let logins = McpLogins(env: env)
            guard let server = logins.servers().first(where: { $0.name == name }) else {
                throw McpServer.BadInput("no shared MCP server named \(McpServer.printable(name))")
            }
            if let folder = try args.string("folder") {
                guard folder.hasPrefix("/") else { throw McpServer.BadInput("folder must be an absolute path") }
                // The folder keeps every other server as it gets them now (as `mcp folder --only`).
                let before = logins.serverNames(for: folder)
                guard before.contains(name) != on else {
                    return Change(changed: false, summary: "\(name) is already \(on ? "on" : "off") in \(folder).", undo: nil)
                }
                try logins.chooseFolder(folder, servers: on ? before + [name] : before.filter { $0 != name })
                return Change(
                    changed: true, summary: "\(name) is now \(on ? "on" : "off") for chats in \(folder).",
                    undo: "switch_mcp_server name=\(name) on=\(!on) folder=\(folder)",
                    detail: ["before": before.joined(separator: ","), "after": logins.serverNames(for: folder).joined(separator: ",")])
            }
            guard server.inEveryFolder != on else {
                return Change(changed: false, summary: "\(name) is already \(on ? "on" : "off") for every folder.", undo: nil)
            }
            try logins.setEverywhere(name, on)
            return Change(changed: true, summary: "\(name) is now \(on ? "on" : "off") for every folder (folder rules still apply).",
                undo: "switch_mcp_server name=\(name) on=\(!on)")
        }
    }
}
