import Foundation

/// A systemd user timer that refreshes every logged-in account's plan usage in the background
/// (Linux), as a fallback for when no Spillover app is running: a headless computer, or the app
/// closed. While the app runs and refreshes, each run finds a recent refresh and does nothing
/// (`LimitsRefresh`).
///
/// Two files go into the user's systemd folder (`$XDG_CONFIG_HOME/systemd/user`, by default
/// `~/.config/systemd/user`): `spillover-usage.service`, which runs
/// `spillover usage --refresh --if-due --by background` once, and `spillover-usage.timer`, which
/// starts it every `LimitsRefresh.cadence`. Neither holds a key, a token or an environment
/// setting: the refresh reads each account's own login where Claude keeps it. Both carry a marker line;
/// files without it are never changed or removed. `systemctl --user` is run through the command
/// runner, and only when it can be found on PATH.
public struct UsageTimer {
    public static let serviceName = "spillover-usage.service"
    public static let timerName = "spillover-usage.timer"
    public static let marker = "# Managed by Spillover (spillover install --usage-timer)."
    /// Minutes between runs: the apps' cadence.
    public static let defaultInterval = Int(LimitsRefresh.cadence / 60)

    private let env: SBEnvironment
    private let runner: CommandRunning

    public init(env: SBEnvironment, runner: CommandRunning = SystemCommandRunner()) {
        self.env = env
        self.runner = runner
    }

    /// The systemd user unit folder.
    public var unitDir: URL {
        if let xdg = env.processEnv["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
            return URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("systemd/user", isDirectory: true)
        }
        return env.home.appendingPathComponent(".config/systemd/user", isDirectory: true)
    }

    public var serviceFile: URL { unitDir.appendingPathComponent(Self.serviceName) }
    public var timerFile: URL { unitDir.appendingPathComponent(Self.timerName) }

    /// True when both files exist and are ours.
    public var isInstalled: Bool { isOurs(serviceFile) && isOurs(timerFile) }

    // MARK: Unit text (pure, tested)

    /// The service: one refresh with the installed CLI copy.
    static func serviceText(cli: String) -> String {
        """
        \(marker)
        [Unit]
        Description=Spillover: refresh plan usage for each account when no app has

        [Service]
        Type=oneshot
        ExecStart=\(execQuote(cli)) usage --refresh --if-due --by background
        Nice=10

        """
    }

    /// The timer: a first run shortly after login, then every `minutes`.
    static func timerText(minutes: Int) -> String {
        let every = max(1, minutes)
        return """
            \(marker)
            [Unit]
            Description=Spillover: refresh plan usage every \(every) minutes when no app has

            [Timer]
            OnStartupSec=2min
            OnUnitActiveSec=\(every)min
            RandomizedDelaySec=15s

            [Install]
            WantedBy=timers.target

            """
    }

    /// Quote a path for `ExecStart=`: double quotes, with `\`, `"` escaped and `%` doubled
    /// (systemd expands `%` specifiers even inside quotes).
    static func execQuote(_ path: String) -> String {
        var out = ""
        for ch in path {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "%": out += "%%"
            default: out.append(ch)
            }
        }
        return "\"\(out)\""
    }

    // MARK: Install / uninstall

    /// Write both files (replacing earlier copies of ours, never anyone else's), then reload
    /// systemd and enable the timer.
    public func install(minutes: Int = defaultInterval) -> [Setup.Step] {
        let cli = env.paths.binDir.appendingPathComponent("spillover").path
        for file in [serviceFile, timerFile] where FileManager.default.fileExists(atPath: file.path) && !isOurs(file) {
            return [Setup.Step(name: "usage timer", ok: false, detail: "\(file.path) exists and was not written by Spillover; left as is")]
        }
        do {
            try FileManager.default.createDirectory(at: unitDir, withIntermediateDirectories: true)
            try SafeFS.writeAtomic(Data(Self.serviceText(cli: cli).utf8), to: serviceFile, mode: 0o644)
            try SafeFS.writeAtomic(Data(Self.timerText(minutes: minutes).utf8), to: timerFile, mode: 0o644)
        } catch {
            // Don't leave half an install behind: remove whatever of ours was written.
            for file in [serviceFile, timerFile] where isOurs(file) { try? FileManager.default.removeItem(at: file) }
            return [Setup.Step(name: "usage timer", ok: false, detail: error.localizedDescription)]
        }
        var steps = [Setup.Step(name: "usage timer", ok: true, detail: "wrote \(serviceFile.path) and \(Self.timerName)")]
        guard let systemctl = systemctlPath() else {
            steps.append(Setup.Step(
                name: "usage timer", ok: false,
                detail: "systemctl not found; enable it with: systemctl --user enable --now \(Self.timerName)"))
            return steps
        }
        steps.append(systemctlStep(systemctl, ["daemon-reload"]))
        steps.append(systemctlStep(systemctl, ["enable", "--now", Self.timerName]))
        return steps
    }

    /// After an update: an installed timer of ours whose files differ from this version's is
    /// written again (an earlier one refreshed every 15 minutes whether or not the app had).
    /// Nothing happens when it is not installed.
    public func refreshIfInstalled(minutes: Int = defaultInterval) -> [Setup.Step] {
        guard isInstalled else { return [] }
        let cli = env.paths.binDir.appendingPathComponent("spillover").path
        let current = [serviceFile, timerFile].map { FileManager.default.contents(atPath: $0.path) }
        let wanted = [Self.serviceText(cli: cli), Self.timerText(minutes: minutes)].map { Data($0.utf8) }
        guard current != wanted.map(Optional.some) else { return [] }
        return install(minutes: minutes).map {
            $0.name == "usage timer" && $0.ok ? Setup.Step(name: "usage timer", ok: true, detail: "updated to refresh only when no app has") : $0
        }
    }

    /// Stop and disable the timer, then remove both files if they are ours. When the timer
    /// cannot be disabled the files are kept, so systemd is not left with a link to a missing
    /// unit; the step says what to run.
    public func uninstall() -> [Setup.Step] {
        let present = [serviceFile, timerFile].filter { isOurs($0) }
        guard !present.isEmpty else { return [] }
        var steps: [Setup.Step] = []
        let systemctl = systemctlPath()
        if isOurs(timerFile) {
            guard let systemctl else {
                return [Setup.Step(
                    name: "usage timer", ok: false,
                    detail: "systemctl not found; kept the files. Run: systemctl --user disable --now \(Self.timerName), then uninstall again")]
            }
            let disable = systemctlStep(systemctl, ["disable", "--now", Self.timerName])
            steps.append(disable)
            guard disable.ok else {
                steps.append(Setup.Step(name: "usage timer", ok: false, detail: "kept \(Self.timerName) because it could not be disabled"))
                return steps
            }
        }
        var failed: [String] = []
        for file in present {
            do { try FileManager.default.removeItem(at: file) } catch { failed.append(file.lastPathComponent) }
        }
        let removed = present.map(\.lastPathComponent).filter { !failed.contains($0) }
        if !removed.isEmpty {
            steps.append(Setup.Step(name: "usage timer", ok: true, detail: "removed \(removed.joined(separator: " and "))"))
        }
        if !failed.isEmpty {
            steps.append(Setup.Step(name: "usage timer", ok: false, detail: "could not remove \(failed.joined(separator: " and "))"))
        }
        if let systemctl { steps.append(systemctlStep(systemctl, ["daemon-reload"])) }
        return steps
    }

    // MARK: Internals

    private func isOurs(_ file: URL) -> Bool {
        guard let data = FileManager.default.contents(atPath: file.path) else { return false }
        return String(decoding: data, as: UTF8.self).hasPrefix(Self.marker)
    }

    private func systemctlPath() -> String? {
        for dir in (env.processEnv["PATH"] ?? "").split(separator: ":") where dir.hasPrefix("/") {
            let candidate = (String(dir) as NSString).appendingPathComponent("systemctl")
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    private func systemctlStep(_ systemctl: String, _ args: [String]) -> Setup.Step {
        let result = runner.run(systemctl, ["--user"] + args, env: nil, timeout: 20)
        let name = "systemctl --user \(args.joined(separator: " "))"
        if result.succeeded { return Setup.Step(name: name, ok: true, detail: "done") }
        let why = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return Setup.Step(name: name, ok: false, detail: why.isEmpty ? "exit \(result.status)" : why)
    }
}
