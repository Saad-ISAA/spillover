import Foundation

/// What assigning a folder to Auto does with the accounts it is limited to.
public enum AutoAccountsChange: Equatable, Sendable {
    /// The folder's own choice stays (every account, when it was not on Auto before).
    case keep
    /// Every account, also ones added later.
    case all
    /// Only these account ids.
    case only([String])
}

/// The accounts an Auto folder is limited to (`Route.accounts`), as they are now: which of them
/// Auto can use, and what the person should know about the others. Auto never uses an account
/// outside the choice; a chosen account it cannot use is left out and named in `notes`.
public struct AutoAccounts: Encodable, Equatable, Sendable {
    /// How a message names an account, by its id.
    public typealias Naming = (String) -> String

    public enum Problem: String, Encodable, Sendable {
        case removed, signedOut, folderMissing
        /// Left out of Auto's own order (`AutoPolicy.order`), which applies to every folder.
        case notInOrder
    }

    public struct Account: Encodable, Equatable, Sendable {
        public let id: String
        /// As shown to the person: an email is masked.
        public let name: String
        /// Why Auto cannot use it; nil when it can.
        public let problem: Problem?
        public let organization: Bool
        /// Auto may move chats, with their history, into it. False for an organization account the
        /// person has not allowed: only new chats start there.
        public let receivesMoves: Bool
        /// At Auto's threshold, or at a cap the person set.
        public let full: Bool
    }

    /// The assigned folder the choice is set on.
    public let folder: String
    /// In the order they were chosen.
    public let accounts: [Account]
    /// Every chosen account Auto can use is full: chats stop at the limit and wait for one of them.
    public let allFull: Bool
    /// When the first of them is expected to have room, while `allFull`.
    public let roomAt: Date?
    /// What the person should know, one sentence or two each.
    public let notes: [String]

    /// What happens to open chats on other accounts, shown where the accounts are chosen; nil when
    /// none may move here (`notes` say so).
    public func openChatsNote(movesOpenChats: Bool) -> String? {
        guard usable.contains(where: \.receivesMoves) else { return nil }
        return movesOpenChats
            ? "Open chats on other accounts move to these when they are idle, once one has room. A reply in progress is never interrupted."
            : "Moving open chats is off, so open chats on other accounts stay where they are."
    }

    /// The chosen accounts Auto can use.
    public var usable: [Account] { accounts.filter { $0.problem == nil } }

    /// Reads the accounts `route` is limited to; nil when it is not limited (or not on Auto).
    public static func report(
        for route: Route, policy: AutoPolicy, profiles: [Profile], snapshots: [String: UsageSnapshot], env: SBEnvironment,
        now: Date = Date(), name: Naming? = nil
    ) -> AutoAccounts? {
        guard let chosen = route.autoAccounts else { return nil }
        let byID = Dictionary(profiles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let candidates = Set(policy.candidates(from: profiles).map(\.id))
        let plans = AccountPlans(env: env)
        let accounts = chosen.map { id -> Account in
            guard let p = byID[id] else {
                return Account(id: id, name: name?(id) ?? id, problem: .removed, organization: false, receivesMoves: false, full: false)
            }
            var problem: Problem?
            if policy.unavailable.contains(id) || isSignedOut(p, env: env) {
                problem = .signedOut
            } else if !candidates.contains(id) {
                problem = hasFolder(p) ? .notInOrder : .folderMissing
            }
            let organization = plans.isOrganization(p)
            return Account(
                id: id, name: name?(id) ?? Delegates.ClaudeAccounts.shown(p), problem: problem, organization: organization,
                receivesMoves: policy.allowsMove(into: id, organizations: organization ? [id] : []),
                full: policy.isFull(snapshots[id], now: now))
        }
        let usable = accounts.filter { $0.problem == nil }
        let allFull = !usable.isEmpty && usable.allSatisfy(\.full)
        let roomAt = allFull ? usable.compactMap { policy.roomAt(snapshots[$0.id], now: now) }.min() : nil
        return AutoAccounts(
            folder: route.folder, accounts: accounts, allFull: allFull, roomAt: roomAt,
            notes: notes(accounts, allFull: allFull, roomAt: roomAt))
    }

    private static func notes(_ accounts: [Account], allFull: Bool, roomAt: Date?) -> [String] {
        var out = accounts.compactMap { a -> String? in
            switch a.problem {
            case .removed?: return "\(a.name == a.id ? "'\(a.id)'" : a.name) was removed, so Auto ignores it here."
            case .signedOut?: return "\(a.name) is signed out, so Auto ignores it here until it is signed in again."
            case .folderMissing?: return "\(a.name)'s settings folder is missing, so Auto ignores it here."
            case .notInOrder?: return "\(a.name) is not in Auto's order, so Auto ignores it here."
            case nil: return nil
            }
        }
        let usable = accounts.filter { $0.problem == nil }
        if usable.isEmpty {
            out.append("None of the accounts chosen for this folder can be used, so Claude does not start here. Auto does not use any other account.")
        }
        out += usable.filter { !$0.receivesMoves }.map {
            "Auto cannot move chats into \($0.name): it is an organization account, and automatic moves into it are not allowed. New chats can start there."
        }
        if !usable.isEmpty, !usable.contains(where: \.receivesMoves) {
            out.append("So a chat on one of them waits there when it is full, and a chat on another account cannot continue here, until automatic moves into them are allowed. No history is lost.")
        }
        if allFull {
            let when = roomAt.map { ", expected \(moment($0))" } ?? ""
            out.append("Every chosen account is full. Chats here stop at the limit and continue when a chosen account has room\(when). Auto does not use any other account.")
        }
        return out
    }

    private static func moment(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE d MMM HH:mm"
        return f.string(from: date)
    }

    /// Why Claude does not start in the folder when no chosen account can be used.
    var noneUsable: String {
        let why = accounts.isEmpty ? "No account is chosen for it." : notes.joined(separator: " ")
        return "\(folder) is on Auto, limited to chosen accounts. \(why) Sign one in, or choose others: spillover route set \"\(folder)\" auto --accounts <id,id,...>"
    }

    /// Why one closed chat is not continued: its history is on `holder`, which the folder does not
    /// use, and Auto may not move it into any chosen account.
    func cannotContinue(holder id: String, name: String) -> String {
        let names = usable.map(\.name).joined(separator: " and ")
        let first = usable.first.map { "allow automatic moves into \($0.name) with: spillover policy org-moves '\($0.id)' on" }
        let chosen = (accounts.filter { $0.problem != .removed }.map(\.id) + [id]).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let own = accounts.contains { $0.id == id }
            ? "make \(name) usable again (sign it in, or put it back in Auto's order)"
            : "add \(name) to this folder's accounts with: spillover route set \"\(folder)\" auto --accounts \(Self.list(chosen))"
        return "This chat is safe: nothing was changed, and its whole history is still on \(name). "
            + "Auto cannot continue it here, because \(folder) does not use \(name) now and Auto may not move chats into \(names) (organization accounts). "
            + "To continue it, \(first.map { $0 + ", or " } ?? "")\(own). Then open the chat again. New chats here start normally."
    }

    /// Ids as `--accounts` takes them. In quotes, as in every message that names an id, so an
    /// answer that must not show ids can find and hide them.
    /// A comma after an account whose id is the word `all`, which alone means every account.
    static func list(_ ids: [String]) -> String { ids == ["all"] ? "'all'," : ids.map { "'\($0)'" }.joined(separator: ",") }

    private static func hasFolder(_ p: Profile) -> Bool {
        guard let dir = p.configDir else { return true }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) && isDir.boolValue
    }

    /// On Linux the login is a file whose existence is enough (it is never read). Elsewhere the app
    /// asks Claude and keeps `AutoPolicy.unavailable`.
    private static func isSignedOut(_ p: Profile, env: SBEnvironment) -> Bool {
        #if os(Linux)
        return hasFolder(p) && !CredentialFile.loginExists(at: CredentialFile.url(for: p, paths: env.paths))
        #else
        return false
        #endif
    }
}
