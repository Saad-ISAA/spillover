import AppKit
import Foundation
import SpilloverCore

/// Resuming chats in their own panel: after Auto moved a chat whose background work stopped with
/// the move, and once a usage limit a chat stopped on has reset (plus a minute's grace). Spillover
/// keeps its own list of stopped chats and acts once per stop; it only types into a chat that is
/// idle with an empty message box, and only after the user has left the keyboard for a moment.
extension AppModel {
    /// Seconds without keyboard or mouse input before Spillover types into a chat.
    static let resumeAfterIdleSeconds: Double = 15

    /// Finds chats stopped by a limit, notes since when each one's account has room, and resumes
    /// the ones that are due. Runs on every refresh; the scan runs in the background.
    func checkStoppedChats() {
        guard !checkingStoppedChats else { return }
        checkingStoppedChats = true
        let env = self.env
        let profiles = self.profiles
        let snapshots = self.snapshots
        let caps = self.autoPolicy.caps
        Task.detached(priority: .utility) {
            let scan = ChatResumes(env: env).scan(profiles: profiles, snapshots: snapshots, caps: caps, record: true)
            let found = scan.chats
            let ready = scan.due.map { (stop: $0.stop, target: $0.target) }
            await MainActor.run {
                self.stoppedChats = found
                self.lastStoppedCheck = Date()
                self.checkingStoppedChats = false
                if self.autoPolicy.resumeChats { self.resumeStoppedChats(ready) }
            }
        }
    }

    /// Asks for the permission typing into VS Code needs, then turns resuming on.
    func setResumeChats(_ on: Bool) {
        if on && !ChatSender.isAllowed { ChatSender.requestPermission() }
        updateAutoPolicy { $0.resumeChats = on }
    }

    // MARK: Resuming

    private func resumeStoppedChats(_ due: [(stop: LimitStop, target: String)]) {
        // Demo homes are only looked at, never typed into.
        guard !due.isEmpty, !DemoSessions.isActive(env) else { return }
        // Chats Orca runs are resumed through Orca by the core.
        var due = due
        if Orca(env: env).isOn {
            let inOrca = due.filter { $0.stop.entrypoint == LimitStops.orcaEntrypoint }
            due.removeAll { $0.stop.entrypoint == LimitStops.orcaEntrypoint }
            if !inOrca.isEmpty { resumeInOrca(inOrca) }
            if due.isEmpty { return }
        }
        // Chats in Herdr terminals are resumed there by the core; the rest go to their panels.
        if Herdr(env: env).isOn {
            resumeInHerdr(due)
            return
        }
        resumeInPanels(due)
    }

    /// Set while chats are being resumed through Orca, so the next check does not start them twice.
    @MainActor private static var resumingInOrca = false

    /// Sends each due Orca chat the resume message through Orca (in the background).
    private func resumeInOrca(_ due: [(stop: LimitStop, target: String)]) {
        guard !Self.resumingInOrca else { return }
        Self.resumingInOrca = true
        let env = self.env
        let profiles = self.profiles
        Task.detached(priority: .utility) {
            let log = LimitResumeLog(env: env)
            for (stop, target) in due {
                guard let profile = profiles.first(where: { $0.id == target }) else { continue }
                let name = (stop.cwd as NSString).lastPathComponent
                switch OrcaChats(env: env).resume(stop, target: profile, profiles: profiles) {
                case .notReachable:
                    _ = log.recordFailedTry(stop, reason: "Orca has no open chat for it")
                case .resumed:
                    log.recordAttempt(stop, outcome: "resumed")
                    await MainActor.run { self.show(.success, "Resumed the \(name) chat in Orca: its limit has reset.") }
                case .needsYou(let what):
                    let first = (log.entries()[stop.conversationId]?.tries ?? 0) == 0
                    _ = log.recordFailedTry(stop, reason: "waiting for an answer in the chat")
                    if first {
                        let text = FrontEndCommands.waitingMessage("the \(name) chat", on: profile, what: what)
                        await MainActor.run { self.show(.info, text) }
                    }
                case .failed(let why):
                    if log.recordFailedTry(stop, reason: why) {
                        await MainActor.run { self.show(.error, "Could not resume the \(name) chat in Orca: \(why)") }
                    }
                }
            }
            await MainActor.run { Self.resumingInOrca = false }
        }
    }

    /// Tries each due chat in its Herdr terminal (in the background); the ones that do not run in
    /// one are then resumed in their editor panels as before.
    /// Set while chats are being resumed in Herdr, so the next check does not start them twice.
    @MainActor private static var resumingInHerdr = false

    private func resumeInHerdr(_ due: [(stop: LimitStop, target: String)]) {
        guard !Self.resumingInHerdr else { return }
        Self.resumingInHerdr = true
        let env = self.env
        let profiles = self.profiles
        Task.detached(priority: .utility) {
            var elsewhere: [(stop: LimitStop, target: String)] = []
            let log = LimitResumeLog(env: env)
            for (stop, target) in due {
                guard let profile = profiles.first(where: { $0.id == target }) else { continue }
                let name = (stop.cwd as NSString).lastPathComponent
                switch await HerdrChats(env: env).resume(stop, target: profile, profiles: profiles) {
                case .notReachable:
                    elsewhere.append((stop, target))
                case .resumed:
                    log.recordAttempt(stop, outcome: "resumed")
                    await MainActor.run { self.show(.success, "Resumed the \(name) chat in its Herdr terminal: its limit has reset.") }
                case .needsYou(let what):
                    // Tried again later (Claude may be answered by then); the person hears once.
                    let first = (log.entries()[stop.conversationId]?.tries ?? 0) == 0
                    _ = log.recordFailedTry(stop, reason: "waiting for an answer in the chat")
                    if first {
                        let text = FrontEndCommands.waitingMessage("the \(name) chat", on: profile, what: what)
                        await MainActor.run { self.show(.info, text) }
                    }
                case .failed(let why):
                    if log.recordFailedTry(stop, reason: why) {
                        await MainActor.run { self.show(.error, "Could not resume the \(name) chat in its Herdr terminal: \(why)") }
                    }
                }
            }
            let rest = elsewhere
            await MainActor.run {
                Self.resumingInHerdr = false
                if rest.isEmpty { self.checkStoppedChats() } else { self.resumeInPanels(rest) }
            }
        }
    }

    private func resumeInPanels(_ due: [(stop: LimitStop, target: String)]) {
        guard !due.isEmpty, ChatSender.isAllowed else { return }
        // Never type while the user is typing: due chats wait for the next quiet refresh.
        guard ChatSender.secondsSinceUserInput >= Self.resumeAfterIdleSeconds else { return }
        let log = LimitResumeLog(env: env)
        for (stop, target) in due {
            let name = Fmt.folderName(stop.cwd)
            guard let title = stop.title else {
                log.recordAttempt(stop, outcome: "its chat title is not known")
                show(.error, "Could not resume the \(name) chat after its limit reset: its title is not known. Send it a message to continue.")
                continue
            }
            do {
                try restartElsewhere(stop, on: target)
                try ChatSender.send(LimitStops.message, toChat: title, conversationId: stop.conversationId, folder: stop.cwd)
                log.recordAttempt(stop, outcome: "resumed")
                confirmResumed(stop, title: title)
            } catch {
                if log.recordFailedTry(stop, reason: error.localizedDescription) {
                    show(.error, "Could not resume “\(title)” (\(name)) after its limit reset: \(error.localizedDescription) Send it a message to continue.")
                }
            }
        }
        checkStoppedChats()
    }

    /// A chat keeps the account its process started on: a message typed into a chat whose process
    /// still runs on the account that hit the limit goes to that account and hits the limit again.
    /// So when the chat's process runs on another account than the one it should continue on, it
    /// is ended first (it is between turns, stopped by the limit); the message then starts it again
    /// through the launcher, on that account and with its history. Chats started without an id in
    /// their arguments cannot be matched to a process and are left as they are.
    private func restartElsewhere(_ stop: LimitStop, on target: String) throws {
        try ChatResumes(env: env).endElsewhere(stop, target: target, profiles: profiles)
    }

    /// The message went out; the chat's transcript shows within a few seconds whether it took.
    private func confirmResumed(_ stop: LimitStop, title: String) {
        let env = self.env
        let profiles = self.profiles
        Task.detached(priority: .utility) {
            let took = await ChatResumes(env: env).confirmResumed(stop, profiles: profiles)
            await MainActor.run {
                let name = Fmt.folderName(stop.cwd)
                if took {
                    self.show(.success, "Resumed “\(title)” (\(name)): its limit has reset.")
                } else {
                    self.show(.error, "Sent “\(title)” (\(name)) a message to resume, but it does not show in the chat yet. Check that chat.")
                }
            }
        }
    }

    /// After Auto moved a chat whose background work stopped with its old process: types the
    /// resume message into that chat's panel once the user has left the keyboard (up to ten
    /// minutes). Returns nil when sent, else why not.
    nonisolated static func resumeMovedChat(
        conversationId: String, folder: String, transcript: URL?
    ) async -> String? {
        guard let transcript, let title = LimitStops.title(transcript: transcript) else {
            return "its chat title is not known"
        }
        var quiet = false
        for _ in 0..<120 {
            quiet = await MainActor.run { ChatSender.secondsSinceUserInput >= resumeAfterIdleSeconds }
            if quiet { break }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
        guard quiet else { return "you kept using the keyboard for ten minutes" }
        return await MainActor.run {
            do {
                try ChatSender.send(movedMessage, toChat: title, conversationId: conversationId, folder: folder)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
    }

    nonisolated static var movedMessage: String { ChatMover.movedMessage }
}
