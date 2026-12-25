import Foundation
import SpilloverCore

extension Commands {
    static let folderUsage = """
        usage: spillover folder model [<folder>] [--json]
               spillover folder model <folder> usual|haiku|sonnet|opus
               spillover folder model <folder> --tier quick|standard|heavy [--accounts own|any|off] [--yes]
               spillover folder model <folder> --accounts own|any|off
               spillover folder model <folder> --reset
        """

    /// `spillover folder model …`: what the Claude chats in a folder (and below) run on. A tier
    /// sends them to other providers, so it is asked about first (`--yes` answers).
    func folder(_ args: Args) throws {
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
