import Foundation
import SpilloverCore

extension Commands {
    /// `spillover mcp-server …`: the MCP server itself (stdio), and setting it up.
    ///
    /// - `mcp-server [--read-only]`: serves the read tools on stdin/stdout.
    /// - `mcp-server --act --bot <name>`: also the act tools, only for the ops bot (`ActGuard`).
    /// - `mcp-server install [--remove]`: gives every account's chats the read-only server.
    /// - `mcp-server ops-bot [<name> | --clear]`: sets (or shows) the ops bot and prints the line
    ///   that gives it the act server.
    /// - `mcp-server status [--json]`, `mcp-server call <read tool> [<json arguments>]`.
    func mcpServer(_ args: Args) async throws {
        switch args.positional(1) {
        case nil:
            try await serveMcp(args)
        case "install":
            try mcpServerInstall(remove: args.flag("remove"))
        case "ops-bot":
            try mcpServerOpsBot(args)
        case "status":
            try mcpServerStatus(json: args.flag("json"))
        case "call":
            guard let tool = args.positional(2) else { throw CLIError.usage("spillover mcp-server call <tool> [<json arguments>]") }
            try await mcpServerCall(tool, arguments: args.positional(3))
        case let other?:
            throw CLIError.usage("Unknown mcp-server command '\(other)'.\n" + Self.mcpServerUsage)
        }
    }

    static let mcpServerUsage = """
        usage: spillover mcp-server [--read-only | --act --bot <ops bot>]
               spillover mcp-server install [--remove]
               spillover mcp-server ops-bot [<bot name> | --clear]
               spillover mcp-server status [--json]
               spillover mcp-server call <read tool> [<json arguments>]
        """

    private func serveMcp(_ args: Args) async throws {
        let act = args.flag("act")
        if act && args.flag("read-only") { throw CLIError.usage("Choose --read-only or --act, not both.") }
        if act {
            let ops = OpsBot(env: env)
            _ = try? ops.migrate()
            let orca = Orca(env: env)
            if let refusal = ActGuard.check(
                bot: args.option("bot"), setting: ops.current(),
                callingBot: { try orca.callingBot() }, idOfBot: { try orca.botId(named: $0) }, keyOfBot: { try orca.botKey(named: $0) },
                remember: { try? ops.remember(botId: $0, for: $1) },
                limit: { OpsLimit.problem(env: env) })
            {
                Out.err("spillover mcp-server: \(refusal.localizedDescription)\n")
                exit(78)
            }
        }
        let tools = SpilloverMcpTools(env: env, mode: act ? .act : .readOnly)
        await tools.server(version: version).serve { line in
            FileHandle.standardOutput.write(Data((line + "\n").utf8))
        }
    }

    /// The installed `spillover` command chats should start (this one, when it is installed).
    private func spilloverCommand() -> String {
        let installed = env.paths.binDir.appendingPathComponent("spillover").path
        if FileManager.default.isExecutableFile(atPath: installed) { return installed }
        return URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func mcpServerInstall(remove: Bool) throws {
        let logins = McpLogins(env: env)
        if remove {
            let changed = try logins.removeOwnServer()
            Out.line(changed ? "Removed. Chats started from now on no longer get Spillover's server." : "It was not installed.")
            return
        }
        let command = spilloverCommand()
        let changed = try logins.installOwnServer(command: command)
        Out.line(changed
            ? "Installed: every account's new chats get '\(McpLogins.ownName)' (\(command) mcp-server, read-only). Restart open chats to give them it. Undo: spillover mcp-server install --remove"
            : "Already installed.")
    }

    private func mcpServerOpsBot(_ args: Args) throws {
        let ops = OpsBot(env: env)
        if args.flag("clear") {
            let folder = ops.current()?.folder
            let tookBack = try ops.clear()
            Out.line("No ops bot now: spillover mcp-server --act refuses to start. Remove its tool in Orca too: orca bot tools rm spillover-ops --bot <name>")
            if tookBack {
                Out.line("Its folder no longer runs on \(OpsBot.model.title) (\(OpsBot.model.title) was set with the ops bot).")
            } else if let folder, FolderModels(env: env).choice(for: folder) != nil {
                Out.line("Its folder keeps the model you set: \(FolderModels(env: env).report(for: folder).summary).")
            }
            return
        }
        guard !args.flag("tier"), args.option("tier") == nil else {
            throw CLIError.usage("The ops bot has no tier of its own. Set what its folder runs on instead: spillover folder model <the bot's folder> haiku|sonnet|opus, or --tier quick|standard|heavy")
        }
        guard let name = args.positional(2) else {
            guard let current = ops.current() else {
                Out.line("No ops bot is set. Set one: spillover mcp-server ops-bot <bot name>")
                return
            }
            Out.line("Ops bot: \(current.name) (folder \(current.folder ?? "unknown"))")
            if let folder = current.folder { Out.line("It runs on: \(FolderModels(env: env).report(for: folder).summary).") }
            Out.line("Give it the act server with:\n  \(OpsBot.addCommand(spillover: spilloverCommand(), bot: current.name))")
            return
        }
        let key: String
        let botId: String
        do {
            botId = try Orca(env: env).botId(named: name)
            key = try Orca(env: env).botKey(named: name)
        } catch {
            throw CLIError.failed("Orca does not confirm a bot named '\(name)': \(error.localizedDescription)")
        }
        let folder = ops.botFolder(name)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            throw CLIError.failed("The bot's folder \(folder.path) is not there yet. Start one chat with the bot, then run this again.")
        }
        let (setting, model) = try ops.set(name: name, key: key, botId: botId, folder: folder.path)
        Out.line("Ops bot: \(setting.name). Its chats can use only Spillover's tools. Restart the ones already open: the act server refuses them until then.")
        switch model {
        case .set:
            Out.line("Its folder had no model set, so its new chats run on \(OpsBot.model.title), on the account the folder uses. " + FolderModels.runningChats)
        case .kept:
            Out.line("What its folder runs on was already set and stays: \(FolderModels(env: env).report(for: folder.path).summary).")
        case .noFolder: break
        }
        Out.line("To change it: spillover folder model \(OpsBot.shellQuote(folder.path)) haiku|sonnet|opus|usual")
        Out.line("Give it the act server (only this bot gets it) with:\n  \(OpsBot.addCommand(spillover: spilloverCommand(), bot: setting.name))")
        Out.line("Undo: spillover mcp-server ops-bot --clear, then orca bot tools rm spillover-ops --bot \(OpsBot.shellQuote(setting.name))")
    }

    private func mcpServerStatus(json: Bool) throws {
        struct Status: Encodable {
            let installed: Bool
            let command: String?
            let opsBot: OpsBot.Setting?
        }
        let status = Status(installed: McpLogins(env: env).ownServer() != nil, command: McpLogins(env: env).ownServer(), opsBot: OpsBot(env: env).current())
        if json { return try Out.json(status) }
        Out.line(status.installed ? "Read-only server: installed for every account (\(status.command ?? ""))." : "Read-only server: not installed (spillover mcp-server install).")
        Out.line(status.opsBot.map { "Ops bot: \($0.name)\($0.folder.map { ", runs on: " + FolderModels(env: env).report(for: $0).summary } ?? "")." } ?? "Ops bot: none (spillover mcp-server ops-bot <name>).")
    }

    /// Runs one read tool, exactly as the server would, and prints its answer.
    private func mcpServerCall(_ tool: String, arguments: String?) async throws {
        let server = SpilloverMcpTools(env: env, mode: .readOnly).server(version: version)
        guard server.toolNames.contains(tool) else {
            throw CLIError.usage("Not a read tool: \(tool). Read tools: \(server.toolNames.joined(separator: ", "))")
        }
        let argsJSON = arguments ?? "{}"
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(argsJSON.utf8)), parsed is [String: Any] else {
            throw CLIError.usage("The arguments must be a JSON object, e.g. '{\"days\": 7}'.")
        }
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": parsed]]
        let line = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        guard let reply = await server.handle(line),
            let obj = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
        else { throw CLIError.failed("no answer") }
        if let error = obj["error"] as? [String: Any] { throw CLIError.failed(error["message"] as? String ?? "failed") }
        let result = obj["result"] as? [String: Any] ?? [:]
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        if result["isError"] as? Bool == true { throw CLIError.failed(text) }
        Out.line(text)
    }
}
