import Foundation

/// `spillover connect …`: everything the command does but reading its arguments and exiting, so
/// tests run it in a home of their own.
///
/// - `connect herdr|orca`: saves the choices given (`--hc`, `--socket`; `--data`, `--profile`,
///   `--cli`; an empty value or `--reset` goes back to finding it), then checks it and lists what
///   it holds, with each folder's account. Exits 1 when it is not reachable.
/// - `connect herdr|orca --check`: only checks and lists; nothing is saved.
/// - `connect herdr|orca --tab on|off`: what that tab of "Folders & bots" shows, with one command:
///   `off` only whether the tool answers, `on` its spaces or bots. Exits 1 when it is not set up.
/// - `connect move <herdr-terminal> [--force]`: moves that Herdr chat into Orca. Exits 0 when it
///   moved, 3 when the chat is busy (run again with --force), 4 when refused (nothing changed),
///   1 when it failed and was put back.
/// - `connect moves`: the record of moves.
public enum ConnectCommand {
    public struct UsageError: Error, Equatable {
        public let text: String
    }

    public static let usage = """
        usage: spillover connect herdr [--hc <path>] [--socket <path>] [--reset] [--check] [--json]
               spillover connect orca [--data <folder>] [--profile <id>] [--cli <path>] [--reset] [--check] [--json]
               spillover connect herdr|orca --tab on|off [--json]
               spillover connect move <herdr-terminal> [--force] [--json]
               spillover connect moves [--json]
        """

    /// Options each tool takes.
    public static let choices: [ConnectionReport.Tool: [String]] = [.herdr: ["hc", "socket"], .orca: ["data", "profile", "cli"]]

    public static func run(
        verb: String?, target: String?, options: [String: String], reset: Bool, check: Bool, force: Bool, json: Bool, tab: String? = nil,
        connections: Connections, mover: () -> ChatToOrca, moves: ConnectionMoveStore, home: String,
        line: (String) -> Void
    ) async throws -> Int32 {
        let tilde = { (path: String) in path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path }
        switch verb {
        case "herdr", "orca":
            let tool = ConnectionReport.Tool(rawValue: verb!)!
            if let tab {
                guard tab == "on" || tab == "off", options.isEmpty, !reset, !check else { throw UsageError(text: usage) }
                let answer = connections.tab(tool, on: tab == "on")
                if json { try line(encode(answer)) } else { describe(answer, tilde: tilde, line: line) }
                return answer.setUp ? 0 : 1
            }
            let given = options.filter { (choices[tool] ?? []).contains($0.key) }
            if check {
                guard given.isEmpty, !reset else { throw UsageError(text: "--check only reads: leave out the choices to save.\n" + usage) }
            } else if !given.isEmpty || reset {
                do {
                    try connections.choose(tool, values: given.mapValues { Optional($0) }, reset: reset)
                } catch {
                    if json { try line(encode(["error": error.localizedDescription])) } else { line("error: \(error.localizedDescription)") }
                    return 4
                }
            }
            let report = connections.check(tool)
            if json { try line(encode(report)) } else { describe(report, tilde: tilde, line: line) }
            return report.reachable ? 0 : 1
        case "move":
            guard let address = target, !address.isEmpty, !address.hasPrefix("-") else { throw UsageError(text: usage) }
            do {
                let record = try await mover().move(terminal: address, force: force)
                if json { try line(encode(record)) } else { line(text(record, tilde: tilde)) }
                return record.status == .moved ? 0 : 1
            } catch let failure as ChatToOrca.Failure {
                let busy: Bool
                if case .busy = failure { busy = true } else { busy = false }
                let outcome = busy ? "busy" : "refused"
                if json {
                    try line(encode(["outcome": outcome, "message": failure.localizedDescription]))
                } else {
                    line(failure.localizedDescription)
                }
                return busy ? 3 : 4
            }
        case "moves":
            moves.settle()
            let all = moves.all()
            if json { try line(encode(all)); return 0 }
            if all.isEmpty { line("No chats were moved between Herdr and Orca.") }
            for record in all { line(text(record, tilde: tilde)) }
            return 0
        default:
            throw UsageError(text: usage)
        }
    }

    static func describe(_ tab: FolderTab, tilde: (String) -> String, line: (String) -> Void) {
        guard tab.setUp else { return line(tab.reason ?? "Not set up.") }
        guard let groups = tab.groups else { return line("Set up.") }
        for group in groups {
            if let title = group.title { line("\(title). \(group.note ?? "")") }
            for row in group.rows { line("  \(row.name)\(row.folder.map { "  \(tilde($0))" } ?? "")") }
        }
    }

    static func describe(_ report: ConnectionReport, tilde: (String) -> String, line: (String) -> Void) {
        line(report.message)
        for s in report.settings {
            let value = s.value.map(tilde) ?? (s.key == "socket" ? "default" : "not found")
            line("  \(pad(s.label + ":", 18))\(value) (\(s.source))")
        }
        for space in report.spaces {
            line("")
            line("  \(space.name)\(space.folder.map { "  \(tilde($0))" } ?? "")\(space.account.map { "  → \(accountText($0))" } ?? "")")
            for chat in space.chats {
                var parts = ["    \(pad(chat.id.isEmpty ? "-" : chat.id, 10))\(chat.title)"]
                if let tab = chat.tab, tab != chat.title { parts.append("[\(tab)]") }
                parts.append(chat.kind)
                if let state = chat.state { parts.append(state) }
                if let folder = chat.folder, folder != space.folder { parts.append(tilde(folder)) }
                if let account = chat.account, account != space.account { parts.append("→ \(accountText(account))") }
                if chat.movable { parts.append("(can move to Orca)") }
                line(parts.joined(separator: "  "))
            }
        }
        if !report.bots.isEmpty {
            line("")
            line("  Bots:")
            for bot in report.bots {
                let note = [bot.agent, bot.paused ? "paused" : nil, ConnectionReport.count(bot.chats, "chat")].compactMap { $0 }
                line("    \(bot.name)  (\(note.joined(separator: ", ")))\(bot.purpose.map { "  \($0)" } ?? "")")
            }
        }
    }

    static func accountText(_ a: ConnectionReport.Account) -> String {
        switch a.source {
        case "mainRepository": return "\(a.name) (through its main repository)"
        default: return a.name
        }
    }

    static func text(_ r: ConnectionMoveRecord, tilde: (String) -> String) -> String {
        let place = [r.space, r.tab].compactMap { $0 }.joined(separator: " / ")
        var out = "\(r.status.rawValue): \(r.title) (\(r.herdrTerminal)\(place.isEmpty ? "" : ", \(place)")) in \(tilde(r.folder))"
        if let handle = r.orcaTerminal, r.status == .moved { out += " → Orca terminal \(handle)" }
        if let account = r.account { out += " on \(account)" }
        if let reason = r.reason { out += "\n  \(reason)" }
        if let warning = r.warning { out += "\n  \(warning)" }
        return out
    }

    static func pad(_ s: String, _ width: Int) -> String {
        s.count >= width ? s + " " : s + String(repeating: " ", count: width - s.count)
    }

    static func encode<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
