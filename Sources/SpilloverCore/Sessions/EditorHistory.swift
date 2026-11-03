import Foundation

/// The VS Code extension shows a chat's history from the normal login's folder
/// (`~/.claude/projects`), whichever account the chat runs on: it reads `CLAUDE_CONFIG_DIR` from
/// its own settings, not from the launcher. A chat that has been running on another account
/// therefore reopens after a reload showing an old copy, or nothing. This keeps that copy current:
/// the newest copy of each VS Code chat is brought there the same way a move brings it to an
/// account (`ConversationStore.ensure`: complete lines only, a copy that is not simply an older
/// version of it is backed up first). On APFS the copy is a clone, so large transcripts cost
/// little. Chats running on the normal login are left alone: Claude writes that copy itself.
public struct EditorHistory {
    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    /// Brings the normal login's copy of every VS Code chat changed within `within` up to date
    /// with its newest copy, except the chats in `skipping`. Returns the chats brought up to date.
    @discardableResult
    public func sync(profiles: [Profile], skipping: Set<String> = [], within: TimeInterval, now: Date = Date()) -> [String] {
        let defaultProfile = profiles.first(where: \.isDefault) ?? .builtInDefault()
        var newest: [String: (profile: Profile, file: URL, modified: Date)] = [:]
        let fm = FileManager.default
        for profile in profiles {
            let projects = URL(fileURLWithPath: profile.configDir ?? env.paths.defaultClaudeDir.path, isDirectory: true)
                .appendingPathComponent("projects", isDirectory: true)
            guard let dirs = try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil) else { continue }
            for dir in dirs {
                let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                for file in files where file.pathExtension == "jsonl" {
                    let id = file.deletingPathExtension().lastPathComponent
                    guard ConversationID.valid(id) != nil,
                        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                        now.timeIntervalSince(modified) <= within
                    else { continue }
                    if let seen = newest[id], seen.modified >= modified { continue }
                    newest[id] = (profile, file, modified)
                }
            }
        }
        let store = ConversationStore(env: env)
        var synced: [String] = []
        for (id, copy) in newest.sorted(by: { $0.key < $1.key }) {
            guard !copy.profile.isDefault, !skipping.contains(id), Self.isEditorChat(copy.file) else { continue }
            if case .copied = (try? store.ensure(id: id, cwd: nil, target: defaultProfile, among: profiles)) ?? .current {
                synced.append(id)
            }
        }
        return synced
    }

    /// A chat started in an editor panel, as opposed to an agent run or a script (only those show
    /// in the panel's history).
    static func isEditorChat(_ transcript: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: transcript) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
        return head.range(of: Data("\"entrypoint\":\"claude-vscode\"".utf8)) != nil
    }
}
