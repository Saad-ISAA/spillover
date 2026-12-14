import Foundation

/// What Spillover asks and sends an Orca chat, so tests can replace it.
public protocol OrcaChatClient: Sendable {
    func chatState(_ sessionId: String) -> Orca.Agent?
    func send(_ text: String, toChat sessionId: String) throws
}

/// Chats running in Orca: resuming them after a limit and telling a moved chat to resume its
/// work, through the `Orca` adapter. An Orca chat whose claude process ends stays open in Orca,
/// which starts it again through Spillover's claude (with `spillover orca on`) on its next
/// message, so the folder's account and the history apply. Spillover sends that message with
/// `orca-ide agent send`, to the chat's own Orca session id only.
public struct OrcaChats {
    public enum Outcome: Equatable, Sendable {
        /// The chat is not an open Orca chat Spillover can reach: the front end's other ways apply.
        case notReachable
        case resumed
        /// Orca says the chat waits for a person (a question or a permission): nothing was sent.
        case needsYou(String)
        case failed(String)
    }

    struct LiveClient: OrcaChatClient {
        let orca: Orca
        func chatState(_ sessionId: String) -> Orca.Agent? { orca.chatState(sessionId) }
        func send(_ text: String, toChat sessionId: String) throws { try orca.send(text, toChat: sessionId) }
    }

    private let env: SBEnvironment
    private let client: OrcaChatClient
    private let sessions: @Sendable () -> [RunningSession]
    private let end: @Sendable (RunningSession) throws -> Bool

    public init(
        env: SBEnvironment, client: OrcaChatClient? = nil, sessions: (@Sendable () -> [RunningSession])? = nil,
        end: @escaping @Sendable (RunningSession) throws -> Bool = { try ChatMover.end($0) }
    ) {
        self.env = env
        self.client = client ?? LiveClient(orca: Orca(env: env))
        self.sessions = sessions ?? { SessionScanner(env: env).scan() }
        self.end = end
    }

    /// The text a front end shows for a chat Orca says waits for a person.
    public static let waitingWhat = "a question or permission request in the Orca chat"

    // MARK: Moves

    /// After a move ended an Orca chat's process: with `resumeWork` (its background work stopped
    /// with the old process), tells it to resume, which starts it again on the new account.
    public func continueMoved(_ request: MoveRequest, resumeWork: Bool) -> ChatMove.Phase {
        guard resumeWork else { return .done }
        guard let id = request.session.orca?.sessionId else { return .workStopped("Orca did not name the chat") }
        switch send(ChatMover.movedMessage, to: id) {
        case .resumed: return .resumed
        case .needsYou(let what): return .needsYou(what, resumesWork: true)
        case .notReachable: return .workStopped("Orca no longer lists the chat")
        case .failed(let why): return .workStopped(why)
        }
    }

    /// Continue: after the person answered the chat, sends `message` to it.
    public func continueWaiting(conversationId: String, message: String) -> Outcome {
        guard let id = sessionId(for: conversationId) else { return .notReachable }
        return send(message, to: id)
    }

    // MARK: Resuming after a limit

    /// Resumes a chat stopped by a limit that runs in Orca. On another account its process is
    /// ended first (it is between turns), so the message starts it again on `target`.
    public func resume(_ stop: LimitStop, target: Profile, profiles: [Profile]) -> Outcome {
        let chats = sessions().filter { $0.orca?.isChat == true }
        // Every running chat's pair first, so a session that moved to another conversation is known.
        remember(chats)
        let running = chats.filter { $0.conversationId == stop.conversationId }
        guard let id = running.first?.orca?.sessionId ?? rememberedSession(for: stop.conversationId) else { return .notReachable }
        if let state = client.chatState(id), state.needsAPerson { return .needsYou(Self.waitingWhat) }
        for session in running {
            let on = SessionScanner.profileId(for: session, profiles: profiles, caseInsensitive: env.caseInsensitivePaths)
            guard on != target.id else { continue }
            do {
                guard try end(session) else { return .failed(ResumeFailure.stillOnOldAccount.localizedDescription) }
            } catch SessionControl.EndError.notTheSameSession {
                // Ended by itself meanwhile only if its process is really gone. One still running
                // stays on the old account: no consent is granted and nothing is sent to it.
                let stillRuns = sessions().contains {
                    !SessionControl.isGone(session, now: $0.pid == session.pid ? $0 : nil)
                }
                if stillRuns { return .failed(ResumeFailure.stillOnOldAccount.localizedDescription) }
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        do {
            try MoveConsents(env: env).grant(stop.conversationId, to: target.id)
        } catch {
            return .failed(error.localizedDescription)
        }
        return send(LimitStops.message, to: id)
    }

    // MARK: Helpers

    private func send(_ text: String, to id: String) -> Outcome {
        guard let state = client.chatState(id) else { return .notReachable }
        if state.needsAPerson { return .needsYou(Self.waitingWhat) }
        do {
            try client.send(text, toChat: id)
            return .resumed
        } catch Orca.Failure.noSuchChat {
            return .notReachable
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func sessionId(for conversationId: String) -> String? {
        let chats = sessions().filter { $0.orca?.isChat == true }
        remember(chats)
        return chats.first { $0.conversationId == conversationId }?.orca?.sessionId ?? rememberedSession(for: conversationId)
    }

    // MARK: Which Orca chat holds a conversation

    /// Orca lists chats by its own session id, not by conversation, and a chat's process may be
    /// gone (between messages, or ended by a move) when it is to be resumed. So the pairs seen on
    /// running chats are kept, the newest 200, in `orca-chats.json`. An Orca session holds one
    /// conversation at a time (a new one after /clear or a resume of another): its newest pair is
    /// kept and the older ones dropped, so a message is never sent into another conversation.
    var memoryFile: URL { env.paths.root.appendingPathComponent("orca-chats.json") }

    public func remember(_ running: [RunningSession]) {
        var map = remembered()
        var order = (map["_order"].map { $0.split(separator: ",").map(String.init) }) ?? []
        var changed = false
        for s in running {
            guard let conversation = s.conversationId, let id = s.orca?.sessionId, s.orca?.isChat == true,
                map[conversation] != id
            else { continue }
            for (other, otherId) in map where other != "_order" && other != conversation && otherId == id {
                map.removeValue(forKey: other)
                order.removeAll { $0 == other }
            }
            map[conversation] = id
            order.removeAll { $0 == conversation }
            order.append(conversation)
            changed = true
        }
        guard changed else { return }
        while order.count > 200 { map.removeValue(forKey: order.removeFirst()) }
        map["_order"] = order.joined(separator: ",")
        guard let data = try? JSONSerialization.data(withJSONObject: map, options: [.sortedKeys]) else { return }
        try? SafeFS.ensureDir(env.paths.root)
        try? SafeFS.writeAtomic(data, to: memoryFile)
    }

    /// The Orca session remembered for `conversation`, only while that pair is the newest for the
    /// session (a file written before older pairs were dropped may still hold them).
    public func rememberedSession(for conversation: String) -> String? {
        let map = remembered()
        guard let id = map[conversation] else { return nil }
        let holders = map.filter { $0.key != "_order" && $0.value == id }.map(\.key)
        if holders == [conversation] { return id }
        let order = (map["_order"].map { $0.split(separator: ",").map(String.init) }) ?? []
        return order.last(where: { holders.contains($0) }) == conversation ? id : nil
    }

    public func remembered() -> [String: String] {
        guard let data = try? Data(contentsOf: memoryFile),
            let map = (try? JSONSerialization.jsonObject(with: data)) as? [String: String]
        else { return [:] }
        return map.filter { $0.key == "_order" || (ConversationID.valid($0.key) != nil && Orca.bareSessionId($0.value) != nil) }
    }
}
