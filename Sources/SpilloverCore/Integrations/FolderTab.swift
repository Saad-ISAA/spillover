import Foundation

/// What the Orca bots or Herdr spaces tab of "Folders & bots" was told: whether the tool is set
/// up and, when it was asked to list them, the rows. A row's account and model are its folder's
/// own settings, so a row only says which folder that is, and only when it is certain.
public struct FolderTab: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Sendable {
        public let name: String
        /// The folder whose account and model the row sets; nil: the row is the name only.
        public let folder: String?
        /// Why there is no folder, for a tooltip.
        public var note: String? = nil
    }

    /// Rows under one heading: no title for this computer's.
    public struct Group: Codable, Equatable, Sendable {
        public let title: String?
        public let note: String?
        public var rows: [Row]
    }

    public let tool: ConnectionReport.Tool
    /// The tool was found and answered.
    public let setUp: Bool
    /// Why it counts as not set up, for a tooltip.
    public var reason: String? = nil
    /// Nil when only asked whether it is set up.
    public var groups: [Group]? = nil

    /// How many rows a tab starts with.
    public static let firstRows = 8

    public static func count(_ groups: [Group]) -> Int { groups.reduce(0) { $0 + $1.rows.count } }

    /// The first `limit` rows, under their headings.
    public static func first(_ limit: Int = firstRows, of groups: [Group]) -> [Group] {
        var left = limit
        return groups.compactMap { group in
            var group = group
            group.rows = Array(group.rows.prefix(left))
            left -= group.rows.count
            return group.rows.isEmpty ? nil : group
        }
    }

    // MARK: Rows (pure, tested)

    /// Orca's bots: this computer's, then each other computer's under its name. `folders` is
    /// `Orca.botFolders()`.
    static func groups(_ bots: [Orca.Bot], folders: [String: [String]]) -> [Group] {
        let here = bots.filter { $0.server == nil }.map { bot -> Row in
            if let found = folders[bot.id], found.count == 1 { return Row(name: bot.name, folder: found[0]) }
            return Row(name: bot.name, folder: nil, note: "Spillover can't tell for certain which folder is this bot's, so it can't show or set its account and model.")
        }
        var order: [String?] = []
        for bot in bots { if let s = bot.server, !order.contains(s.name) { order.append(s.name) } }
        return (here.isEmpty ? [] : [Group(title: nil, note: nil, rows: here)]) + order.map { name in
            Group(
                title: name.map { "On \($0)" } ?? "On another computer", note: "Their accounts and models are set on that computer.",
                rows: bots.filter { $0.server.map { $0.name == name } ?? false }.map { Row(name: $0.name, folder: nil) })
        }
    }

    /// Herdr's spaces. Herdr gives a space no folder, so it has one only when every terminal with a
    /// folder is in the same one.
    static func groups(_ terminals: [Herdr.TerminalInfo], env: SBEnvironment) -> [Group] {
        var rows = Connections.bySpace(terminals).map { space, members -> Row in
            guard let space else { return Row(name: "Other", folder: nil, note: "These terminals are in no space.") }
            let paths = members.compactMap(\.cwd).map { PathNormalizer.normalize($0, caseInsensitive: env.caseInsensitivePaths, home: env.home.path) }
            guard let first = paths.first else { return Row(name: space, folder: nil, note: "None of its terminals has a folder.") }
            guard let first, paths.allSatisfy({ $0?.key == first.key }) else {
                return Row(name: space, folder: nil, note: "Its terminals are in more than one folder. Set each folder's account and model in the Folders tab.")
            }
            return Row(name: space, folder: first.display)
        }
        if terminals.contains(where: \.unread) {
            rows.append(Row(name: "Unknown", folder: nil, note: "Herdr did not say which space or folder some terminals are in. Refresh to ask again."))
        }
        return rows.isEmpty ? [] : [Group(title: nil, note: nil, rows: rows)]
    }
}

extension Connections {
    /// What a tab of "Folders & bots" needs, with one command (Herdr's list may take more, see `Herdr.terminals`). Off: only whether the tool is set
    /// up, never a list. On: the list, which is also the check.
    public func tab(_ tool: ConnectionReport.Tool, on: Bool) -> FolderTab {
        do {
            switch tool {
            case .orca:
                let orca = Orca(env: env, runner: runner)
                guard orca.isFound else { return FolderTab(tool: tool, setUp: false, reason: Orca.notFoundReason + ".") }
                if on { return FolderTab(tool: tool, setUp: true, groups: FolderTab.groups(try orca.bots(), folders: orca.botFolders())) }
                guard orca.serves() else {
                    return FolderTab(tool: tool, setUp: false, reason: "Orca is installed but not answering. Start Orca, then refresh.")
                }
            case .herdr:
                let herdr = Herdr(env: env, runner: runner)
                guard herdr.isFound else { return FolderTab(tool: tool, setUp: false, reason: "Herdr's hc command was not found.") }
                if on { return FolderTab(tool: tool, setUp: true, groups: FolderTab.groups(try herdr.terminals(), env: env)) }
                _ = try herdr.serverVersion()
            }
            return FolderTab(tool: tool, setUp: true)
        } catch {
            let name = tool == .orca ? "Orca" : "Herdr"
            return FolderTab(tool: tool, setUp: false, reason: "\(name) is installed but not answering (\(Redaction.scrub(error.localizedDescription))).")
        }
    }
}

/// One tab while it is open: what was last answered, and which answer is still awaited. The Mac app
/// keeps one per tab; the desktop app's is `lib/folderTab.ts`, with the same rules.
public struct FolderTabState: Equatable, Sendable {
    /// What the tab shows.
    public enum Shown: Equatable, Sendable {
        /// Nothing is known yet.
        case checking
        case setUpFirst(reason: String?)
        case off
        /// Switched on, and the first list has not arrived.
        case loading
        case rows([FolderTab.Group])
    }

    public private(set) var answer: FolderTab?
    public private(set) var waiting = false
    private var asked = 0

    public init() {}

    /// The tab was opened, refreshed or switched on: the answer to take carries this number.
    public mutating func ask() -> Int {
        asked += 1
        waiting = true
        return asked
    }

    /// The tab was left or switched off: whatever is still on its way is dropped.
    public mutating func drop() {
        asked += 1
        waiting = false
    }

    /// False when the answer came too late and was dropped.
    @discardableResult
    public mutating func take(_ new: FolderTab, asked number: Int) -> Bool {
        guard number == asked, waiting else { return false }
        answer = new
        waiting = false
        return true
    }

    /// The one rule for what is shown.
    public func shown(on: Bool) -> Shown {
        guard let answer else { return .checking }
        guard answer.setUp else { return .setUpFirst(reason: answer.reason) }
        guard on else { return .off }
        return answer.groups.map(Shown.rows) ?? .loading
    }
}
