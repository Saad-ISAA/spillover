import Foundation
import SpilloverCore

extension Commands {
    /// `spillover orca status|on|off [--json]`.
    func orca(_ args: Args) throws {
        let setup = OrcaSetup(env: env)
        let report: OrcaSetup.Report
        switch args.positional(1) {
        case nil, "status": report = setup.status()
        case "on": report = try setup.on()
        case "off": report = try setup.off()
        default: throw CLIError.usage("usage: spillover orca status|on|off [--json]")
        }
        if args.flag("json") { return try Out.json(report) }
        Out.line(report.message)
        guard report.installed else { return }
        Out.line("  Orca data:        \(report.dataDir.replacingOccurrences(of: env.home.path, with: "~"))")
        Out.line("  Profile:          \(report.profile.map { "\($0) (\(report.profileSource ?? ""))" } ?? "not found")")
        if let running = report.running { Out.line("  Running:          \(running ? "yes" : "no")") }
        Out.line("  Restarted by:     \(report.service ?? "hand (Spillover cannot restart Orca here)")")
        Out.line("  Claude command:   \(report.claudeCommand.map { $0.replacingOccurrences(of: env.home.path, with: "~") } ?? "Orca's own")\(report.claudeSetByHand ? " (set by hand)" : "")")
        Out.line("  Session search:   \(report.sessionSearch ? "on" : "off")")
        for folder in report.searchFolders {
            Out.line("    searches \(folder.replacingOccurrences(of: env.home.path, with: "~"))/projects")
        }
        if let check = report.corruptionCheck {
            Out.line("  Log check:        \(check == "passed" ? "no corrupt-document" : "Orca's log could not be read")")
        }
        if let backup = report.backup { Out.line("  Backup:           \(backup.replacingOccurrences(of: env.home.path, with: "~"))") }
    }
}
