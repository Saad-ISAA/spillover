import Foundation
import SpilloverCore

extension Commands {
    /// `spillover orca status|on|off [--force] [--json]`. on and off are refused while Orca
    /// agents are working; --force restarts Orca anyway. With --json that refusal is a report
    /// whose outcome is `busy` (so the app can ask, then run again with --force).
    func orca(_ args: Args) throws {
        let setup = OrcaSetup(env: env)
        let force = args.flag("force")
        var report: OrcaSetup.Report
        do {
            switch args.positional(1) {
            case nil, "status": report = setup.status()
            case "on": report = try setup.on(force: force)
            case "off": report = try setup.off(force: force)
            default: throw CLIError.usage("usage: spillover orca status|on|off [--force] [--json]")
            }
        } catch let failure as OrcaSetup.Failure where args.flag("json") && failure.needsForce {
            report = setup.status()
            report.outcome = "busy"
            report.message = failure.localizedDescription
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
