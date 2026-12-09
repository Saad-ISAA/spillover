import Foundation

/// Documentation only: `SPILLOVER_DEMO_SESSIONS=<file>` lists made-up chats instead of the real
/// process table, so screenshots of a demo home never show the machine's own folders. Nothing is
/// moved or ended while it is set.
public enum DemoSessionsFile {
    private struct Entry: Decodable {
        let pid: Int32
        /// Relative to the demo home.
        let folder: String
        let account: String
        let editor: Bool
        let minutesAgo: Double
        let conversation: String?
    }

    public static func isActive(_ env: SBEnvironment) -> Bool { env.processEnv["SPILLOVER_DEMO_SESSIONS"] != nil }

    /// Nil when no demo file is set; an empty list when it cannot be read.
    public static func load(_ env: SBEnvironment, now: Date = Date()) -> [RunningSession]? {
        guard let path = env.processEnv["SPILLOVER_DEMO_SESSIONS"] else { return nil }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
            let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { return [] }
        let profiles = (try? ProfileStore(env: env).all()) ?? []
        // The Claude extension's id is the host of its reopen link.
        let extensionId = Editor.code.claudeSessionURL(UUID().uuidString.lowercased())?.host ?? "claude-code"
        let editorBinary = env.home.appendingPathComponent(
            ".vscode/extensions/\(extensionId)-2.1.0/resources/native-binary/claude").path
        let terminalBinary = env.home.appendingPathComponent(".local/share/claude/versions/2.1.0").path
        return entries.map { e in
            RunningSession(
                pid: e.pid, executable: e.editor ? editorBinary : terminalBinary,
                cwd: env.home.appendingPathComponent(e.folder).path,
                configDir: profiles.first { $0.id == e.account }?.configDir, spilloverProfile: nil,
                startedAt: now.addingTimeInterval(-e.minutesAgo * 60), conversationId: e.conversation)
        }
    }
}
