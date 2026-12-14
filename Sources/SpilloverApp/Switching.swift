import AppKit
import Foundation
import SpilloverCore

/// A VS Code window as the app sees it: the folder its chats run in, and those chats.
struct OpenWindow: Identifiable {
    let folder: String
    var sessions: [SessionAssessment]
    var id: String { folder }
}

/// Moving chats between accounts. A move keeps the conversation: its transcript is copied to the
/// new account and the chat's process is ended at a turn boundary with no background task
/// running; the chat stays in its panel and its next message starts it on the new account.
extension AppModel {
    /// Chats grouped by the folder that decides their account (the assigned folder, or the
    /// chat's own folder when nothing is assigned).
    var openWindows: [OpenWindow] {
        ChatMover.windows(sessions, resolution: resolution(for:)).map { OpenWindow(folder: $0.folder, sessions: $0.sessions) }
    }

    /// Give a folder another account and move the chats already open in it.
    func switchWindow(folder: String, to profileId: String) {
        assign(folder: folder, to: profileId)
        moveStaleChats(inside: folder)
    }

    /// Restart one chat that is still on its old account.
    func restartOnAssignedAccount(_ a: SessionAssessment) {
        startMove(a, automatic: false)
    }

    /// Notification action "Move work to …": moves what runs on `from` without rewriting more
    /// assignments than the click implies. Folders assigned to `from` are reassigned; Auto folders
    /// keep Auto (their chats move because `from` ran low); folders pinned to a third account are
    /// left alone; open folders without an assignment that run on `from` get `to`.
    func moveWork(from: String, to: String) {
        let running = openWindows.filter { w in w.sessions.contains { $0.actualProfileId == from } }.map(\.folder)
        let plan = ChatMover.moveWorkPlan(from: from, routes: routes, openFoldersRunningFrom: running, resolution: resolution(for:))
        for f in plan.reassign { switchWindow(folder: f, to: to) }
        for f in plan.restartOnly { moveStaleChats(inside: f) }
        if plan.reassign.isEmpty && plan.restartOnly.isEmpty {
            show(.info, "Nothing to move: no folder or open chat uses that account right now.")
        }
    }

    /// Auto folders: move open chats off an account that ran low, at their next idle moment.
    func autoMoveChatsIfNeeded() {
        let candidates = ChatMover.automaticCandidates(
            sessions, policy: autoPolicy, moves: moves, snapshots: snapshots, now: now, resolution: resolution(for:),
            herdr: Herdr(env: env).isOn, orca: Orca(env: env).isOn)
        for a in candidates { startMove(a, automatic: true) }
    }

    /// Keeps Auto away from accounts that are not logged in.
    func syncAutoAvailability() {
        let loggedOut = profiles.filter { if case .loggedOut = statuses[$0.id] { return true } else { return false } }
            .map(\.id).sorted()
        guard loggedOut != autoPolicy.unavailable.sorted() else { return }
        updateAutoPolicy { $0.unavailable = loggedOut }
    }

    func updateAutoPolicy(_ change: (inout AutoPolicy) -> Void) {
        var policy = autoPolicy
        change(&policy)
        do {
            try AutoPolicyStore(env: env).save(policy)
            autoPolicy = policy
        } catch {
            show(.error, error.localizedDescription)
        }
    }

    /// Accounts in the order Auto uses to break ties, for display.
    var autoOrder: [Profile] { autoPolicy.ordered(profiles) }

    func move(for a: SessionAssessment) -> ChatMove? {
        a.session.conversationId.flatMap { moves[$0] }
    }

    // MARK: The move itself

    private func moveStaleChats(inside folder: String) {
        let env = self.env
        Task.detached(priority: .userInitiated) {
            let scanner = SessionScanner(env: env)
            let assessed = scanner.assess(DemoSessions.load(env) ?? scanner.scan())
            await MainActor.run {
                self.sessions = assessed
                for a in assessed where self.isInside(a.session.cwd, folder: folder) {
                    if case .stale = a.state { self.startMove(a, automatic: false) }
                }
            }
        }
    }

    private func startMove(_ a: SessionAssessment, automatic: Bool, confirmed: Bool = false) {
        let inProgress = a.session.conversationId.map { moves[$0]?.inProgress == true } ?? false
        let env = self.env
        let check = ChatMover.check(
            a, automatic: automatic, profiles: profiles, demo: DemoSessions.isActive(env), inProgress: inProgress,
            editorConnected: { self.editorStatus[$0] == .installed },
            loggedOut: { if case .loggedOut = self.statuses[$0] { return true } else { return false } },
            herdr: Herdr(env: env).isOn, confirmed: confirmed,
            targetFacts: { ChatMover.TargetFacts.live($0, env: env) }, orca: Orca(env: env).isOn)
        let request: MoveRequest
        switch check {
        case .start(let r): request = r
        case .confirm(let warning, _):
            // An organization account: its admins may be able to read the moved chat.
            let alert = NSAlert()
            alert.messageText = "Move this chat to an organization account?"
            alert.informativeText = warning
            alert.addButton(withTitle: "Move")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn { startMove(a, automatic: automatic, confirmed: true) }
            return
        case .skip: return
        case .info(let text):
            show(.info, text)
            return
        case .error(let text):
            show(.error, text)
            return
        }
        let id = request.conversationId, cwd = request.cwd, target = request.target, source = request.source
        moves[id] = ChatMove(conversationId: id, folder: cwd, toProfileId: target.id, automatic: automatic, phase: .waiting)

        let profiles = self.profiles
        let pid = request.session.pid
        // A chat in a Herdr terminal is started again there by the core, which can also tell it
        // to resume its work (no Accessibility needed).
        let inHerdr = request.session.editor == nil && request.session.herdr != nil
        // So is an Orca chat: Orca starts it again through Spillover's claude on its next message,
        // which the core can send it.
        let inOrca = request.session.editor == nil && request.session.orca?.isChat == true && Orca(env: env).isOn
        Task.detached(priority: .userInitiated) {
            do {
                // With resuming on, no move waits for background work (one asked for in Folders or
                // Sessions included): the chat is told to resume its work in its panel on the new
                // account right after the switch. Without it, only an automatic move whose account
                // is about to stop working goes ahead anyway.
                let ending = try await ChatMover(env: env).perform(
                    request, automatic: automatic, profiles: profiles,
                    stillBehind: { await MainActor.run { self.isStillBehind(pid) } },
                    stopsWork: {
                        await MainActor.run {
                            (self.autoPolicy.resumeChats && (inHerdr || inOrca || ChatSender.isAllowed))
                                || (automatic && self.autoPolicy.isNearlyOut(self.snapshots[source.id], now: Date()))
                        }
                    },
                    switching: { await MainActor.run { self.moves[id]?.phase = .switching } })
                switch ending {
                case .dropped:
                    await MainActor.run { self.moves[id] = nil }
                case .closed:
                    await MainActor.run { self.finishMove(id, .closed, target: target, folder: cwd) }
                case .ended(let hadBackgroundWork) where inHerdr:
                    // Only an automatic move types "resume all work"; a chat the person moved is
                    // left for them to continue.
                    let resumes = await MainActor.run { self.autoPolicy.resumeChats }
                    let moved = await HerdrChats(env: env).continueMoved(
                        request,
                        resumeWork: ChatMover.tellsMovedChatToResume(automatic: automatic, hadBackgroundWork: hadBackgroundWork, resumeChats: resumes))
                    let outcome: ChatMove.Phase
                    if case .done = moved, hadBackgroundWork { outcome = .workStopped(automatic ? "resuming chats is off" : nil) } else { outcome = moved }
                    await MainActor.run { self.finishMove(id, outcome, target: target, folder: cwd) }
                case .ended(let hadBackgroundWork) where inOrca:
                    let resumes = await MainActor.run { self.autoPolicy.resumeChats }
                    let moved = OrcaChats(env: env).continueMoved(
                        request,
                        resumeWork: ChatMover.tellsMovedChatToResume(automatic: automatic, hadBackgroundWork: hadBackgroundWork, resumeChats: resumes))
                    let outcome: ChatMove.Phase
                    if case .done = moved, hadBackgroundWork { outcome = .workStopped(automatic ? "resuming chats is off" : nil) } else { outcome = moved }
                    await MainActor.run { self.finishMove(id, outcome, target: target, folder: cwd) }
                case .ended(let hadBackgroundWork) where hadBackgroundWork:
                    let resumes = await MainActor.run {
                        ChatMover.tellsMovedChatToResume(
                            automatic: automatic, hadBackgroundWork: true, resumeChats: self.autoPolicy.resumeChats && ChatSender.isAllowed)
                    }
                    var why: String? = automatic ? "resuming chats is off" : nil
                    if resumes {
                        let transcript = ConversationStore(env: env).transcript(id: id, cwd: cwd, in: target)
                        why = await Self.resumeMovedChat(conversationId: id, folder: cwd, transcript: transcript)
                    }
                    let outcome: ChatMove.Phase = why == nil ? .resumed : .workStopped(why)
                    await MainActor.run { self.finishMove(id, outcome, target: target, folder: cwd) }
                case .ended:
                    let outcome = await ChatMover.confirmAccount(conversationId: id, on: target, env: env)
                    await MainActor.run { self.finishMove(id, outcome, target: target, folder: cwd) }
                }
            } catch {
                await MainActor.run {
                    self.finishMove(id, .failed(error.localizedDescription), target: target, folder: cwd)
                }
            }
        }
    }

    private func finishMove(_ id: String, _ phase: ChatMove.Phase, target: Profile, folder: String) {
        moves[id]?.phase = phase
        moves[id]?.finishedAt = Date()
        if let message = ChatMover.outcomeMessage(phase, target: target, folder: folder) {
            switch message.notice {
            case .success: show(.success, message.text)
            case .info: show(.info, message.text)
            case .error: show(.error, message.text)
            }
        }
        refreshSessions()
    }

    /// True while the chat with this pid still runs on an account its folder has moved away from.
    private func isStillBehind(_ pid: Int32) -> Bool {
        guard let a = sessions.first(where: { $0.session.pid == pid }) else { return true }
        if case .stale = a.state { return true }
        return false
    }

    private func isInside(_ cwd: String?, folder: String) -> Bool {
        ChatMover.isInside(cwd, folder: folder, caseInsensitive: env.caseInsensitivePaths)
    }
}
