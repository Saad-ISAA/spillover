import Foundation

/// Chat moves and resuming after limits, for front ends that drive them through the `spillover`
/// command (`spillover chats …`). Typing into a chat's panel is not available there: a chat whose
/// background work stopped, or whose limit reset, continues with the next message the user sends.
extension FrontEndCommands {
    /// How one move went.
    public struct MoveReport: Encodable, Equatable, Sendable {
        /// done, resumed, workStopped, closed, needsYou (restarted, but Claude waits for an answer
        /// in the chat: see message), failed, dropped (an automatic move whose account has room
        /// again), needsConfirmation (the target belongs to an organization: show message and
        /// ask; run again with --confirmed to move) or skipped (nothing to do, or the move cannot
        /// go ahead: see message).
        public let outcome: String
        /// success, info or error; nil when there is nothing to show.
        public let notice: String?
        public let message: String?
        public let conversationId: String?
        public let folder: String?
        public let targetProfileId: String?
        /// needsYou only: once the person answered, Continue (`chats continue <id> --moved`) tells
        /// the chat to resume the background work the move stopped.
        public var continueResumesWork: Bool? = nil
    }

    /// What the resume check found: every stopped chat, and the ones due to continue now.
    public struct ResumeCheck: Encodable, Sendable {
        public struct Due: Encodable, Equatable, Sendable {
            public let conversationId: String
            public let title: String?
            public let cwd: String
            public let targetProfileId: String
        }
        public let stoppedChats: [StateReport.StoppedChat]
        public let due: [Due]
    }

    /// The outcome of getting a stopped chat ready to continue on its account.
    public struct PrepareReport: Encodable, Equatable, Sendable {
        public let conversationId: String
        public let targetProfileId: String
        /// ready (send the chat a message to continue) or failed.
        public let outcome: String
        public let message: String
    }

    // MARK: chats move

    /// `chats move <pid> [--auto] [--confirmed]`: moves the chat with this pid to the account its
    /// folder now uses, waiting for its turn to end. `--confirmed`: the person accepted the warning
    /// for an organization account. `editorConnected` and `loggedOut` default to what this machine
    /// shows; tests pass their own.
    public func moveChat(
        _ args: [String], poll: TimeInterval = 5, maxWait: TimeInterval = 6 * 3600, confirmAttempts: Int = 20,
        editorConnected: ((Editor) -> Bool)? = nil, loggedOut: @escaping (String) -> Bool = { _ in false },
        herdrChats: HerdrChats? = nil, now: Date = Date(), orcaChats: OrcaChats? = nil
    ) async throws -> MoveReport {
        let automatic = args.contains("--auto")
        let confirmed = args.contains("--confirmed")
        let rest = args.filter { $0 != "--auto" && $0 != "--confirmed" }
        guard rest.count == 1, let pid = Int32(rest[0]), pid > 0 else {
            throw UsageError("usage: spillover chats move <pid> [--auto] [--confirmed] --json")
        }
        let scanner = SessionScanner(env: env)
        guard let assessment = scanner.assess(scanner.scan()).first(where: { $0.session.pid == pid }) else {
            return MoveReport(
                outcome: "skipped", notice: "info", message: "No Claude chat runs with pid \(pid).",
                conversationId: nil, folder: nil, targetProfileId: nil)
        }
        let profiles = (try? service.allProfiles()) ?? [Profile.builtInDefault()]
        let herdrOn = Herdr(env: env).isOn
        let orcaOn = Orca(env: env).isOn
        // An automatic move is only for chats in Auto folders whose new account has room, with
        // moving open chats turned on.
        if automatic {
            let candidates = ChatMover.automaticCandidates(
                [assessment], policy: AutoPolicyStore(env: env).current(), moves: [:],
                snapshots: service.usageSnapshots(), now: now, resolution: { service.resolve(folder: $0) }, herdr: herdrOn, orca: orcaOn)
            if candidates.isEmpty {
                return MoveReport(
                    outcome: "skipped", notice: nil, message: nil, conversationId: assessment.session.conversationId,
                    folder: assessment.session.cwd, targetProfileId: nil)
            }
        }
        let installer = VSCodeInstaller(env: env)
        let connected = editorConnected ?? { installer.status(of: $0) == .installed }
        let check = ChatMover.check(
            assessment, automatic: automatic, profiles: profiles, demo: DemoSessionsFile.isActive(env),
            inProgress: false, editorConnected: connected, loggedOut: loggedOut, herdr: herdrOn,
            confirmed: confirmed, targetFacts: { [env] in ChatMover.TargetFacts.live($0, env: env) }, orca: orcaOn)
        let request: MoveRequest
        switch check {
        case .start(let r): request = r
        case .confirm(let warning, let r):
            return MoveReport(
                outcome: "needsConfirmation", notice: "info", message: warning, conversationId: r.conversationId,
                folder: r.cwd, targetProfileId: r.target.id)
        case .skip:
            return MoveReport(
                outcome: "skipped", notice: nil, message: nil, conversationId: assessment.session.conversationId,
                folder: assessment.session.cwd, targetProfileId: nil)
        case .info(let text), .error(let text):
            let notice = { if case .info = check { return "info" } else { return "error" } }()
            return MoveReport(
                outcome: "skipped", notice: notice, message: text, conversationId: assessment.session.conversationId,
                folder: assessment.session.cwd, targetProfileId: nil)
        }

        let env = self.env
        let policy = AutoPolicyStore(env: env).current()
        let sourceSnapshot = service.usageSnapshots()[request.source.id]
        // A chat in a Herdr terminal can be told to resume its work after the switch.
        let inHerdr = herdrOn && request.session.editor == nil && request.session.herdr != nil
        // So can an Orca chat: the message starts it again on the new account.
        let inOrca = orcaOn && request.session.editor == nil && request.session.orca?.isChat == true
        let tellsToResume = (inHerdr || inOrca) && policy.resumeChats
        let phase: ChatMove.Phase
        do {
            let ending = try await ChatMover(env: env).perform(
                request, automatic: automatic, profiles: profiles,
                stillBehind: {
                    let s = SessionScanner(env: env)
                    guard let a = s.assess(s.scan()).first(where: { $0.session.pid == pid }) else { return true }
                    if case .stale = a.state { return true }
                    return false
                },
                // Only a chat that can be told to resume its work (in a Herdr terminal, with
                // resuming on), or an automatic move whose account is about to stop working, goes
                // ahead while background work runs.
                stopsWork: { tellsToResume || (automatic && policy.isNearlyOut(sourceSnapshot, now: Date())) },
                switching: {}, poll: poll, maxWait: maxWait)
            switch ending {
            case .dropped:
                return MoveReport(
                    outcome: "dropped", notice: nil, message: nil, conversationId: request.conversationId,
                    folder: request.cwd, targetProfileId: request.target.id)
            case .closed:
                phase = .closed
            case .ended(let hadBackgroundWork) where inHerdr:
                let chats = herdrChats ?? HerdrChats(env: env)
                // Only an automatic move types "resume all work": a chat the person moved is left
                // for them to continue (after a limit, LimitStops resumes it, not this).
                let restarted = await chats.continueMoved(request, resumeWork: ChatMover.tellsMovedChatToResume(automatic: automatic, hadBackgroundWork: hadBackgroundWork, resumeChats: tellsToResume))
                if case .done = restarted, hadBackgroundWork {
                    phase = .workStopped(automatic ? "resuming chats is off" : nil)
                } else {
                    phase = restarted
                }
            case .ended(let hadBackgroundWork) where inOrca:
                let chats = orcaChats ?? OrcaChats(env: env)
                let resumeWork = ChatMover.tellsMovedChatToResume(
                    automatic: automatic, hadBackgroundWork: hadBackgroundWork, resumeChats: tellsToResume)
                let restarted = chats.continueMoved(request, resumeWork: resumeWork)
                if case .done = restarted, hadBackgroundWork {
                    phase = .workStopped(automatic ? "resuming chats is off" : nil)
                } else {
                    phase = restarted
                }
            case .ended(let hadBackgroundWork):
                phase = hadBackgroundWork
                    ? .workStopped(nil)
                    : await ChatMover.confirmAccount(
                        conversationId: request.conversationId, on: request.target, env: env, attempts: confirmAttempts)
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
        let message = ChatMover.outcomeMessage(phase, target: request.target, folder: request.cwd)
        var report = MoveReport(
            outcome: Self.name(phase), notice: message?.notice.rawValue, message: message?.text,
            conversationId: request.conversationId, folder: request.cwd, targetProfileId: request.target.id)
        if case .needsYou(_, let resumesWork) = phase { report.continueResumesWork = resumesWork }
        return report
    }

    static func name(_ phase: ChatMove.Phase) -> String {
        switch phase {
        case .waiting: return "waiting"
        case .switching: return "switching"
        case .done: return "done"
        case .resumed: return "resumed"
        case .workStopped: return "workStopped"
        case .closed: return "closed"
        case .needsYou: return "needsYou"
        case .failed: return "failed"
        }
    }

    // MARK: chats resume

    public struct ResumeReport: Encodable, Equatable, Sendable {
        public let conversationId: String
        /// resumed, notReachable (not in a Herdr terminal: use Continue), off (resuming chats or
        /// Herdr is off), notDue, needsYou (Claude waits for an answer in the chat: see message;
        /// it is tried again later) or failed.
        public let outcome: String
        public let message: String?
    }

    /// `chats resume <conversation-id>`: a due chat that runs in a Herdr terminal is resumed there
    /// (restarted on its account first when it runs on another one). The attempt is recorded, so
    /// the chat is not resumed twice for one stop.
    public func resumeInHerdr(
        _ args: [String], herdrChats: HerdrChats? = nil, now: Date = Date(), orcaChats: OrcaChats? = nil
    ) async throws -> ResumeReport {
        guard args.count == 1, let id = ConversationID.valid(args[0]) else {
            throw UsageError("usage: spillover chats resume <conversation-id> --json")
        }
        let policy = AutoPolicyStore(env: env).current()
        if policy.resumeChats, Orca(env: env).isOn,
            let report = resumeInOrca(id, chats: orcaChats ?? OrcaChats(env: env), policy: policy, now: now)
        {
            return report
        }
        guard policy.resumeChats, Herdr(env: env).isOn else {
            return ResumeReport(conversationId: id, outcome: "off", message: nil)
        }
        let profiles = (try? service.allProfiles()) ?? [Profile.builtInDefault()]
        let found = ChatResumes(env: env).scan(
            profiles: profiles, snapshots: service.usageSnapshots(), caps: policy.caps, record: false, now: now)
        guard let due = found.due.first(where: { $0.stop.conversationId == id }),
            let target = profiles.first(where: { $0.id == due.target })
        else {
            return ResumeReport(conversationId: id, outcome: "notDue", message: nil)
        }
        let name = (due.stop.cwd as NSString).lastPathComponent
        let chat = due.stop.title.map { "“\($0)” (\(name))" } ?? "the \(name) chat"
        let log = LimitResumeLog(env: env)
        switch await (herdrChats ?? HerdrChats(env: env)).resume(due.stop, target: target, profiles: profiles) {
        case .notReachable:
            return ResumeReport(conversationId: id, outcome: "notReachable", message: nil)
        case .resumed:
            log.recordAttempt(due.stop, outcome: "resumed", at: now)
            return ResumeReport(
                conversationId: id, outcome: "resumed", message: "Resumed \(chat) in its Herdr terminal on \(target.displayName).")
        case .needsYou(let what):
            // Counts as a try, so it is tried again (and Continue stays offered) without asking
            // twice; the person hears about it the first time.
            let first = (log.entries()[id]?.tries ?? 0) == 0
            _ = log.recordFailedTry(due.stop, reason: "waiting for an answer in the chat", at: now)
            return ResumeReport(
                conversationId: id, outcome: "needsYou",
                message: first ? Self.waitingMessage(chat, on: target, what: what) : nil)
        case .failed(let why):
            let report = log.recordFailedTry(due.stop, reason: why, at: now)
            return ResumeReport(
                conversationId: id, outcome: "failed",
                message: report ? "Could not resume \(chat) after its limit reset: \(why)" : nil)
        }
    }

    /// A due chat that Orca runs (Orca set up through Spillover) is resumed by sending it the
    /// message through Orca. nil: not an Orca chat, so the Herdr way applies.
    func resumeInOrca(_ id: String, chats: OrcaChats, policy: AutoPolicy, now: Date) -> ResumeReport? {
        let profiles = (try? service.allProfiles()) ?? [Profile.builtInDefault()]
        let found = ChatResumes(env: env).scan(
            profiles: profiles, snapshots: service.usageSnapshots(), caps: policy.caps, record: false, now: now)
        guard let due = found.due.first(where: { $0.stop.conversationId == id }),
            due.stop.entrypoint == LimitStops.orcaEntrypoint,
            let target = profiles.first(where: { $0.id == due.target })
        else { return nil }
        let name = (due.stop.cwd as NSString).lastPathComponent
        let chat = due.stop.title.map { "“\($0)” (\(name))" } ?? "the \(name) chat"
        let log = LimitResumeLog(env: env)
        switch chats.resume(due.stop, target: target, profiles: profiles) {
        case .notReachable:
            return ResumeReport(conversationId: id, outcome: "notReachable", message: nil)
        case .resumed:
            log.recordAttempt(due.stop, outcome: "resumed", at: now)
            return ResumeReport(conversationId: id, outcome: "resumed", message: "Resumed \(chat) in Orca on \(target.displayName).")
        case .needsYou(let what):
            let first = (log.entries()[id]?.tries ?? 0) == 0
            _ = log.recordFailedTry(due.stop, reason: "waiting for an answer in the chat", at: now)
            return ResumeReport(
                conversationId: id, outcome: "needsYou", message: first ? Self.waitingMessage(chat, on: target, what: what) : nil)
        case .failed(let why):
            let report = log.recordFailedTry(due.stop, reason: why, at: now)
            return ResumeReport(
                conversationId: id, outcome: "failed", message: report ? "Could not resume \(chat) after its limit reset: \(why)" : nil)
        }
    }

    public static func waitingMessage(_ chat: String, on target: Profile, what: String) -> String {
        "\(chat.prefix(1).uppercased() + chat.dropFirst()) is on \(target.displayName), but Claude is waiting for your answer: \(what). Open the chat and answer Claude's question, then press Continue."
    }

    // MARK: chats continue

    /// `chats continue <conversation-id> [--moved]`: after the person answered Claude's question
    /// in a Herdr terminal, types the resume message there (`--moved`: the one for work a move
    /// stopped). Never types into a chat that still waits on a question.
    public func continueInHerdr(
        _ args: [String], herdrChats: HerdrChats? = nil, orcaChats: OrcaChats? = nil
    ) async throws -> ResumeReport {
        let moved = args.contains("--moved")
        let rest = args.filter { $0 != "--moved" }
        guard rest.count == 1, let id = ConversationID.valid(rest[0]) else {
            throw UsageError("usage: spillover chats continue <conversation-id> [--moved] --json")
        }
        if Orca(env: env).isOn {
            let text = moved ? ChatMover.movedMessage : LimitStops.message
            switch (orcaChats ?? OrcaChats(env: env)).continueWaiting(conversationId: id, message: text) {
            case .notReachable:
                break  // Not an Orca chat: the Herdr way below.
            case .resumed:
                return ResumeReport(conversationId: id, outcome: "resumed", message: "Told the chat to continue (\"\(text)\").")
            case .needsYou(let what):
                return ResumeReport(
                    conversationId: id, outcome: "needsYou",
                    message: "Claude is still waiting for your answer: \(what). Answer it in the chat, then press Continue again.")
            case .failed(let why):
                return ResumeReport(conversationId: id, outcome: "failed", message: "Could not continue the chat: \(why)")
            }
        }
        guard Herdr(env: env).isOn else { return ResumeReport(conversationId: id, outcome: "off", message: nil) }
        let profiles = (try? service.allProfiles()) ?? [Profile.builtInDefault()]
        let text = moved ? ChatMover.movedMessage : LimitStops.message
        switch await (herdrChats ?? HerdrChats(env: env)).continueWaiting(conversationId: id, message: text, profiles: profiles) {
        case .notReachable:
            return ResumeReport(
                conversationId: id, outcome: "notReachable",
                message: "That chat no longer runs in a Herdr terminal. Send it a message to continue.")
        case .resumed:
            return ResumeReport(conversationId: id, outcome: "resumed", message: "Told the chat to continue (\"\(text)\").")
        case .needsYou(let what):
            return ResumeReport(
                conversationId: id, outcome: "needsYou",
                message: "Claude is still waiting for your answer: \(what). Answer it in the chat, then press Continue again.")
        case .failed(let why):
            return ResumeReport(conversationId: id, outcome: "failed", message: "Could not continue the chat: \(why)")
        }
    }

    // MARK: chats check / prepare

    /// `chats check`: finds chats stopped by a limit or paused at a cap, notes since when each
    /// one's account has room (in the resume log), and lists the ones due to continue now.
    public func resumeCheck(now: Date = Date()) -> ResumeCheck {
        if Orca(env: env).isOn {
            // Which Orca chat holds which conversation, while their processes run.
            OrcaChats(env: env).remember(SessionScanner(env: env).scan().filter { $0.orca?.isChat == true })
        }
        let profiles = (try? service.allProfiles()) ?? [Profile.builtInDefault()]
        let policy = AutoPolicyStore(env: env).current()
        let found = ChatResumes(env: env).scan(
            profiles: profiles, snapshots: service.usageSnapshots(), caps: policy.caps, record: true, now: now)
        return ResumeCheck(
            stoppedChats: found.chats.map { StateReport.row($0, now: now) },
            due: found.due.map {
                ResumeCheck.Due(conversationId: $0.stop.conversationId, title: $0.stop.title, cwd: $0.stop.cwd, targetProfileId: $0.target)
            })
    }

    /// `chats prepare <conversation-id>`: a due chat whose process still runs on the account that
    /// stopped it is ended, so the next message the user sends starts it on its account. The
    /// attempt is recorded, so the chat is not offered again for this stop.
    public func prepareResume(_ args: [String], now: Date = Date()) throws -> PrepareReport {
        guard args.count == 1, let id = ConversationID.valid(args[0]) else {
            throw UsageError("usage: spillover chats prepare <conversation-id> --json")
        }
        let profiles = (try? service.allProfiles()) ?? [Profile.builtInDefault()]
        let policy = AutoPolicyStore(env: env).current()
        let resumes = ChatResumes(env: env)
        let found = resumes.scan(
            profiles: profiles, snapshots: service.usageSnapshots(), caps: policy.caps, record: false, now: now)
        guard let chat = found.chats.first(where: { $0.stop.conversationId == id }) else {
            throw FrontEndCommands.UsageError("No stopped chat has the id \(id).")
        }
        guard let target = chat.targetProfileId else {
            return PrepareReport(
                conversationId: id, targetProfileId: "", outcome: "failed",
                message: chat.problem ?? "Its folder's account cannot be used right now (see Folders & bots).")
        }
        let log = LimitResumeLog(env: env)
        do {
            try resumes.endElsewhere(chat.stop, target: target, profiles: profiles)
            log.recordAttempt(chat.stop, outcome: "ready", at: now)
            return PrepareReport(
                conversationId: id, targetProfileId: target, outcome: "ready",
                message: "Send the chat a message (for example \"\(LimitStops.message)\") to continue on \(target).")
        } catch {
            _ = log.recordFailedTry(chat.stop, reason: error.localizedDescription, at: now)
            return PrepareReport(
                conversationId: id, targetProfileId: target, outcome: "failed", message: error.localizedDescription)
        }
    }
}
