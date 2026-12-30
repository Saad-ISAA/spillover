import Foundation

/// Chats Spillover was asked to continue on another account (a move, or a resume after a limit
/// on the account its folder now uses), for a short while after that decision. The only reader and
/// writer of `moved-chats.json`.
///
/// Claude asks before a conversation started on one login continues on another ("Copy to … and
/// continue", then, for an organization, that its admins may be able to read it). For a chat
/// Spillover moves, the person already decided that in Spillover (and confirmed it for an
/// organization account, or allowed it for Auto), so the launcher turns that question off for
/// this conversation on this account only, with Claude's documented
/// `CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG=1`. Every other resume still gets Claude's question.
public struct MoveConsents {
    /// Claude Code's documented switch for its "this session belongs to another account" question.
    public static let accountDialogKey = "CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG"
    /// How long a decision covers restarts of the chat (a panel restarts it on its next message).
    public static let lifetime: TimeInterval = 30 * 60

    struct Entry: Codable, Equatable {
        var profileId: String
        var until: Date
    }

    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    private var file: URL { env.paths.root.appendingPathComponent("moved-chats.json") }

    /// Records that conversation `id` may continue on `profileId` without Claude's question.
    public func grant(_ id: String, to profileId: String, now: Date = Date()) throws {
        guard ConversationID.valid(id) != nil else { return }
        try SafeFS.withLock(root: env.paths.root) {
            var all = load().filter { $0.value.until > now }
            all[id] = Entry(profileId: profileId, until: now.addingTimeInterval(Self.lifetime))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try SafeFS.writeAtomic(try encoder.encode(all), to: file)
        }
    }

    /// True while a decision covers conversation `id` continuing on `profileId`.
    public func allows(_ id: String, on profileId: String, now: Date = Date()) -> Bool {
        guard let entry = load()[id] else { return false }
        return entry.profileId == profileId && entry.until > now
    }

    /// The account the latest decision moved conversation `id` to, and when, while it counts.
    func latest(_ id: String, now: Date = Date()) -> (profileId: String, at: Date)? {
        guard let entry = load()[id], entry.until > now else { return nil }
        return (entry.profileId, entry.until.addingTimeInterval(-Self.lifetime))
    }

    private func load() -> [String: Entry] {
        guard SafeFS.trustProblem(file, name: "moved-chats.json") == nil, let data = try? Data(contentsOf: file) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: Entry].self, from: data)) ?? [:]
    }
}
