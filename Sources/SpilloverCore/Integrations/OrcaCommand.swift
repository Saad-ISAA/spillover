import Foundation

/// `spillover orca status|on|off [--force] [--json]`: everything the command does but reading its
/// arguments and exiting, so tests run it with a setup of their own. on and off are refused while
/// Orca agents are working or waiting for an answer; --force restarts Orca anyway. A refusal
/// prints a report (outcome `busy` or `refused`; the JSON is the same report as on success) and
/// exits 3 (busy: run again with --force) or 4 (refused: nothing changed, try again later).
public enum OrcaCommand {
    public struct UsageError: Error, Equatable {
        public let text: String
    }

    public static let usage = "usage: spillover orca status|on|off [--force] [--json]"

    /// Runs `verb` (nil: status) and writes its output through `line`. Returns the exit code.
    public static func run(
        _ verb: String?, force: Bool, json: Bool, setup: OrcaSetup, home: String, line: (String) -> Void
    ) throws -> Int32 {
        let report: OrcaSetup.Report
        var code: Int32 = 0
        switch verb {
        case nil, "status": report = setup.status()
        case "on": (report, code) = try setup.commandResult { try setup.on(force: force) }
        case "off": (report, code) = try setup.commandResult { try setup.off(force: force) }
        default: throw UsageError(text: usage)
        }
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            line(String(decoding: try encoder.encode(report), as: UTF8.self))
            return code
        }
        let tilde = { (path: String) in path.replacingOccurrences(of: home, with: "~") }
        line(report.message)
        guard report.installed else { return code }
        line("  Orca data:        \(tilde(report.dataDir))")
        line("  Profile:          \(report.profile.map { "\($0) (\(report.profileSource ?? ""))" } ?? "not found")")
        if let running = report.running { line("  Running:          \(running ? "yes" : "no")") }
        line("  Restarted by:     \(report.service ?? "hand (Spillover cannot restart Orca here)")")
        line("  Claude command:   \(report.claudeCommand.map(tilde) ?? "Orca's own")\(report.claudeSetByHand ? " (set by hand)" : "")")
        line("  Session search:   \(report.sessionSearch ? "on" : "off")")
        for folder in report.searchFolders { line("    searches \(tilde(folder))/projects") }
        if let check = report.corruptionCheck {
            line("  Log check:        \(check == "passed" ? "no corrupt-document" : "Orca's log could not be read")")
        }
        if let backup = report.backup { line("  Backup:           \(tilde(backup))") }
        return code
    }
}
