import Foundation

/// Keeps tests off the machine they run on. A test run has its own homes, but the login's service
/// manager, the gateway's port and the process table are the real ones, and a live gateway may be
/// serving chats there. In a test run the real command runner refuses to start what could reach
/// them, and `SessionControl` signals only processes the run started itself.
enum TestRunGuard {
    private static let managers: Set = ["systemctl", "launchctl", "lsof", "kill", "pkill", "killall", "fuser", "systemd-run"]

    /// Why `executable` may not run now; nil when it may. Stand-ins in temporary folders may.
    static func refusal(_ executable: String, _ args: [String], isTestRun: Bool = SBEnvironment.isTestRun) -> String? {
        guard isTestRun else { return nil }
        let path = URL(fileURLWithPath: executable).resolvingSymlinksInPath().path
        let temporary = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
        if managers.contains((executable as NSString).lastPathComponent), !path.hasPrefix(temporary + "/") {
            return "refused in a test run: \(executable)"
        }
        let port = ":\(Delegates.port)"
        if args.contains(where: { $0 == "\(Delegates.port)" || $0.contains("127.0.0.1" + port) || $0.contains("localhost" + port) || $0.contains("[::1]" + port) }) {
            return "refused in a test run: the gateway's real port"
        }
        return nil
    }

    static func maySignal(_ pid: Int32, isTestRun: Bool = SBEnvironment.isTestRun) -> Bool {
        !isTestRun || SessionScanner.descends(pid, from: getpid())
    }
}
