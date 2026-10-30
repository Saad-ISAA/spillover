import Foundation
import SpilloverCore

/// Pausing chats at a cap the user set: when an account reaches one, the chats running on it in
/// folders assigned to it are ended at their next pause (never mid-reply) and noted, so they are
/// resumed in their own panel once that window resets. Chats in Auto folders are moved to another
/// account instead (Auto counts a capped account as full).
extension AppModel {
    /// Runs on every refresh.
    func pauseChatsAtCaps() {
        guard !DemoSessions.isActive(env), !autoPolicy.caps.isEmpty else { return }
        for a in sessions where a.state == .matches {
            guard let id = a.session.conversationId, a.session.editor != nil, let cwd = a.session.cwd,
                !pausingChats.contains(id), move(for: a)?.inProgress != true,
                let account = a.actualProfileId,
                case .routed(_, let route) = resolution(for: cwd), route.profileId == account,
                autoPolicy.capReached(snapshots[account], now: now) != nil,
                let profile = profile(id: account)
            else { continue }
            pause(a.session, conversationId: id, folder: cwd, on: profile)
        }
    }

    private func pause(_ session: RunningSession, conversationId id: String, folder: String, on profile: Profile) {
        pausingChats.insert(id)
        let env = self.env
        Task.detached(priority: .userInitiated) {
            let conversations = ConversationStore(env: env)
            var paused = false
            let deadline = Date().addingTimeInterval(6 * 3600)
            while Date() < deadline {
                // Dropped when the window resets first, or the folder no longer uses this account.
                let stillCapped = await MainActor.run { () -> Bool in
                    guard case .routed(_, let route) = self.resolution(for: folder), route.profileId == profile.id else { return false }
                    return self.autoPolicy.capReached(self.snapshots[profile.id], now: Date()) != nil
                }
                guard stillCapped, SessionControl.isRunning(session.pid) else { break }
                if let transcript = conversations.transcript(id: id, cwd: folder, in: profile),
                    ConversationActivity.state(transcript: transcript) != .busy
                {
                    CapPauses(env: env).record(
                        conversationId: id,
                        .init(cwd: folder, title: LimitStops.title(transcript: transcript), profileId: profile.id, pausedAt: Date()))
                    do {
                        try SessionControl.end(session)
                    } catch {
                        CapPauses(env: env).remove(id)
                        break
                    }
                    for _ in 0..<25 where SessionControl.isRunning(session.pid) {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                    if SessionControl.isRunning(session.pid) { try? SessionControl.end(session, force: true) }
                    paused = true
                    break
                }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
            let done = paused
            await MainActor.run {
                self.pausingChats.remove(id)
                if done {
                    let window = self.autoPolicy.capReached(self.snapshots[profile.id], now: Date())
                    let reset = window.map { " It resumes after that window resets (\(Fmt.moment($0.resetsAt, now: self.now)))." } ?? ""
                    self.show(.info, "\(Fmt.folderName(folder)) chat paused: \(profile.displayName) reached the cap you set.\(reset)")
                }
                self.refreshSessions()
            }
        }
    }
}
