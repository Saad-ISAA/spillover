import Foundation
import SpilloverCore

extension Commands {
    static let folderUsage = """
        usage: spillover folder model [<folder>] [--json]
               spillover folder model <folder> usual|haiku|sonnet|opus
               spillover folder model <folder> --tier quick|standard|heavy [--accounts own|any|off] [--yes]
               spillover folder model <folder> --accounts own|any|off
               spillover folder model <folder> --reset
               spillover folder servers [<folder>] [--json]
               spillover folder servers <folder> --leave-out <name,name,...> [--yes]
               spillover folder servers <folder> --none | --reset
        """

    /// `spillover folder model …`: what the Claude chats in a folder (and below) run on. A tier
    /// sends them to other providers, so it is asked about first (`--yes` answers).
    func folder(_ args: Args) throws {
        if args.positional(1) == "servers" { return try folderServers(args) }
        guard args.positional(1) == "model", args.positional(4) == nil else { throw CLIError.usage(Self.folderUsage) }
        let store = FolderModels(env: env)
        let folder = absolute(args.positional(2) ?? FileManager.default.currentDirectoryPath)
        let named = args.positional(3)
        let changes = [named != nil, args.option("tier") != nil, args.flag("reset")].filter { $0 }.count
        guard changes <= 1, changes == 0 || args.positional(2) != nil, !args.flag("tier") else { throw CLIError.usage(Self.folderUsage) }
        // Which Claude accounts a tier's chats may start on: with --tier, or on its own for a folder
        // that has a tier of its own.
        var accounts: TierAccounts?
        if args.flag("accounts") || args.option("accounts") != nil {
            guard let a = args.option("accounts").flatMap(TierAccounts.init(rawValue:)), args.positional(2) != nil,
                named == nil, !args.flag("reset")
            else { throw CLIError.usage(Self.folderUsage) }
            accounts = a
        }

        if args.flag("reset") {
            let had = try store.reset(folder: folder)
            Out.line(had ? "Its own setting is gone." : "It had no setting of its own.")
        } else if let id = named ?? args.option("tier").map({ "tier:" + $0 }) {
            guard let model = FolderModel(id: id) else { throw CLIError.usage(Self.folderUsage) }
            if let warning = store.warning(for: model) {
                guard store.choices().contains(where: { $0.id == model.id }) else { throw FolderModels.Failure.noModels }
                try accept(warning, args)
            }
            try store.set(folder: folder, to: model, accounts: accounts)
        } else if let accounts {
            try store.setAccounts(folder: folder, accounts)
        }
        if args.flag("json") { return try Out.json(store.report(for: folder)) }
        if let problem = store.problem { Out.line("folder-models.json can't be used (\(problem)), so every folder runs Claude as usual.") }
        let report = store.report(for: folder)
        Out.line("\(folder): \(report.summary).")
        // The account choice of the folder whose tier this is, set now or before.
        if let shown = accounts ?? report.accounts.flatMap(TierAccounts.init(rawValue:)) {
            Out.line("Claude accounts for its chats: \(shown.title).")
            if shown == .any { Out.line(FolderModels.anyAccountNote) }
        }
        if changes > 0 || accounts != nil { Out.line("New chats in this folder and the folders below it follow this. " + FolderModels.runningChats) }
    }

    private struct ServersAnswer: Encodable {
        let folder: String
        /// What applies now, and where it is set; nil when nothing is left out here or above.
        let choice: FolderServers.Choice?
        let servers: [ToolServers.Server]
        let problem: String?
        /// That Spillover's MCP servers are chosen elsewhere; nil without any.
        let underMcp: String?
    }

    /// `spillover folder servers …`: the tool servers (MCP) a folder's chats start without. Names
    /// only: a server's settings can hold keys and are never shown.
    private func folderServers(_ args: Args) throws {
        let store = FolderServers(env: env)
        let folder = absolute(args.positional(2) ?? FileManager.default.currentDirectoryPath)
        let changes = [args.option("leave-out") != nil, args.flag("none"), args.flag("reset")].filter { $0 }.count
        guard args.positional(3) == nil, changes <= 1, changes == 0 || args.positional(2) != nil, !args.flag("leave-out") else {
            throw CLIError.usage(Self.folderUsage)
        }
        if args.flag("reset") {
            try store.reset(folder: folder)
        } else if args.flag("none") {
            try store.set(folder: folder, leaveOut: [])
        } else if let list = args.option("leave-out") {
            let names = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !names.isEmpty else { throw CLIError.usage(Self.folderUsage) }
            let underMcp = McpLogins(env: env).servers().map(\.name)
            if let name = names.first(where: underMcp.contains) { throw FolderServers.Failure.underMcp(name, folder: folder) }
            let before = store.choice(for: folder)?.leaveOut ?? []
            let known = ToolServers(env: env).list(for: folder, chosen: before)
            if let unknown = names.first(where: { n in !known.contains { $0.name == n } }) {
                throw CLIError.failed("No tool server named '\(unknown)' for this folder. See them with: spillover folder servers \"\(folder)\"")
            }
            let warnings = known.filter { names.contains($0.name) && !before.contains($0.name) }.compactMap { s in s.warning.map { "\(s.name): \($0)" } }
            if !warnings.isEmpty { try accept(warnings.joined(separator: "\n"), args) }
            try store.set(folder: folder, leaveOut: names)
        }
        let choice = store.choice(for: folder)
        let servers = ToolServers(env: env).list(for: folder, chosen: choice?.leaveOut ?? [])
        let underMcp = ToolServers(env: env).underMcp(for: folder)
        if args.flag("json") { return try Out.json(ServersAnswer(folder: folder, choice: choice, servers: servers, problem: store.problem, underMcp: underMcp)) }
        if let problem = store.problem { Out.line("The file with the saved choices can't be used (\(problem)), so chats start with every tool server.") }
        let out = Set(choice?.leaveOut ?? [])
        if servers.isEmpty { Out.line("No tool servers are set up for this folder.") }
        Out.table(servers.map { s in
            [out.contains(s.name) ? "left out" : "on", s.name, s.from ?? "not set up here now", s.process || s.from == nil ? "" : "remote, uses no memory here"]
        })
        if let underMcp { Out.line(underMcp) }
        if let choice { Out.line("\(out.isEmpty ? "Every tool server is on" : "Left out: \(out.sorted().joined(separator: ", "))") (set on \(choice.setOn)).") }
        if changes > 0 { Out.line(FolderServers.about + " " + FolderServers.runningChats) }
    }

    /// Throws unless the person goes ahead.
    private func accept(_ warning: String, _ args: Args) throws {
        if args.flag("yes") {
            if !args.flag("json") { Out.line(warning) }
            return
        }
        guard isatty(STDIN_FILENO) != 0 else { throw CLIError.usage("\(warning)\nAdd --yes to go ahead. Nothing was changed.") }
        Out.line(warning)
        FileHandle.standardOutput.write(Data("Go ahead? [y/N] ".utf8))
        guard ["y", "yes"].contains((readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()) else {
            throw CLIError.failed("Left as it is.")
        }
    }
}
