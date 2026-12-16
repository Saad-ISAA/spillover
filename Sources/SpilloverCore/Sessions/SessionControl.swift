#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// The only code that signals another process. It ends one Claude chat process so the editor can
/// start it again (through the launcher, on the folder's current account) and resume it.
public enum SessionControl {
    public enum EndError: Error, Equatable, LocalizedError {
        /// The process is gone or is no longer the chat that was chosen (pids are reused).
        case notTheSameSession
        case signalFailed(Int32)

        public var errorDescription: String? {
            switch self {
            case .notTheSameSession: return "That Claude session is no longer running."
            case .signalFailed(let e): return "Could not stop the Claude session (\(String(cString: strerror(e))))."
            }
        }
    }

    /// Ends `session` after checking that its pid still belongs to the same chat process: same
    /// executable, folder, start, user, and the conversation its arguments name. (Not the
    /// conversation it holds now: after `/clear` the same process holds another, and it is still
    /// the process to end.) It is sent SIGINT, which a chat between turns
    /// handles as a clean exit; the editor then shows no error. `force` sends SIGTERM instead, for a
    /// chat that did not exit (the editor reports that exit as an error until the chat reopens).
    public static func end(_ session: RunningSession, force: Bool = false) throws {
        guard let current = SessionScanner.session(pid: session.pid), isSameChat(session, current) else {
            throw EndError.notTheSameSession
        }
        guard TestRunGuard.maySignal(session.pid) else { throw EndError.signalFailed(EPERM) }
        if kill(session.pid, force ? SIGTERM : SIGINT) != 0 { throw EndError.signalFailed(errno) }
    }

    /// True while a process with this pid exists.
    public static func isRunning(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Asks a helper Spillover started itself (the delegates' gateway) to stop: SIGTERM, or
    /// SIGKILL with `force`. True when the signal was sent.
    @discardableResult
    static func stopHelper(_ pid: Int32, force: Bool = false) -> Bool {
        guard pid > 1, TestRunGuard.maySignal(pid) else { return false }
        return kill(pid, force ? SIGKILL : SIGTERM) == 0
    }

    /// Lets a process that was stopped for touching the terminal before it owned it carry on.
    static func wake(_ pid: Int32) {
        _ = kill(pid, SIGCONT)
    }

    static func isSameChat(_ a: RunningSession, _ b: RunningSession) -> Bool {
        a.pid == b.pid && a.executable == b.executable && a.cwd == b.cwd
            && a.argumentsConversationId == b.argumentsConversationId && a.startedAt == b.startedAt
    }

    /// True when `session`'s process has really ended: no Claude process with its pid, or one that
    /// started at another time (the pid was reused). After `end` throws `notTheSameSession`, only
    /// this counts as "it ended by itself"; anything else is still running on its old account.
    public static func isGone(_ session: RunningSession) -> Bool {
        isGone(session, now: SessionScanner.session(pid: session.pid))
    }

    /// Pure rule (tested): `current` is what runs as the pid now.
    static func isGone(_ session: RunningSession, now current: RunningSession?) -> Bool {
        guard let current else { return true }
        return current.startedAt != session.startedAt || current.executable != session.executable
    }
}
