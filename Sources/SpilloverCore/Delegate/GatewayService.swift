import Foundation

/// The service that keeps the delegate gateway up: a systemd user unit on Linux, a LaunchAgent on
/// a Mac. Both run `GatewayLauncher` and start it again whenever it ends. Only `Delegates` uses
/// this; every front end goes through `Delegates`. The definition carries a marker line, and a file
/// without it is never changed or removed. No key is ever written into it.
struct GatewayService {
    enum Kind: String, Equatable, Sendable {
        case systemd, launchd
    }

    static let unitName = "spillover-gateway.service"
    static let label = "app.spillover.gateway"
    static let marker = "Managed by Spillover (spillover delegate gateway install)."

    let kind: Kind
    let env: SBEnvironment
    let runner: CommandRunning
    /// systemctl or launchctl.
    let manager: String
    let python: String
    let launcher: String
    let port: Int

    /// The service's name as its manager knows it.
    var name: String { kind == .systemd ? Self.unitName : Self.label }

    var file: URL {
        switch kind {
        case .systemd:
            return SBEnvironment.linuxConfigHome(env: env.processEnv, home: env.home)
                .appendingPathComponent("systemd/user", isDirectory: true).appendingPathComponent(Self.unitName)
        case .launchd:
            return env.home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
                .appendingPathComponent(Self.label + ".plist")
        }
    }

    // MARK: Definition (pure, tested)

    var command: [String] {
        [python, launcher, String(port), "--rev", String(GatewayLauncher.revision), "--by", kind.rawValue]
    }

    var definition: String { kind == .systemd ? unit : plist }

    private var unit: String {
        """
        # \(Self.marker)
        [Unit]
        Description=Spillover: the delegate gateway on 127.0.0.1:\(port)
        StartLimitIntervalSec=0

        [Service]
        Type=simple
        ExecStart=\(command.map(UsageTimer.execQuote).joined(separator: " "))
        Restart=always
        RestartSec=2
        KillMode=mixed
        TimeoutStopSec=20
        UMask=0077

        [Install]
        WantedBy=default.target

        """
    }

    private var plist: String {
        func xml(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <!-- \(Self.marker) -->
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Label</key><string>\(Self.label)</string>
                <key>ProgramArguments</key>
                <array>
            \(command.map { "        <string>\(xml($0))</string>" }.joined(separator: "\n"))
                </array>
                <key>RunAtLoad</key><true/>
                <key>KeepAlive</key><true/>
                <key>ThrottleInterval</key><integer>5</integer>
                <key>ExitTimeOut</key><integer>20</integer>
                <key>Umask</key><integer>63</integer>
            </dict>
            </plist>

            """
    }

    /// The launcher revision a definition runs.
    static func revision(in text: String) -> Int? {
        guard let flag = text.range(of: "--rev") else { return nil }
        let digits = text[flag.upperBound...].drop { !$0.isNumber }.prefix { $0.isNumber }
        return Int(digits)
    }

    // MARK: State

    private var installed: String? {
        guard let text = try? String(contentsOf: file, encoding: .utf8), text.contains(Self.marker) else { return nil }
        return text
    }

    var isInstalled: Bool { installed != nil }

    /// Installed with what this version would write, or by a newer Spillover.
    var isCurrent: Bool {
        guard let text = installed else { return false }
        return text == definition || (Self.revision(in: text) ?? 0) > GatewayLauncher.revision
    }

    /// The service manager answers for this user (a machine can have systemd and no user session).
    var isAvailable: Bool {
        switch kind {
        case .systemd: return ask(["show", "-p", "Version"]).succeeded
        case .launchd: return ask(["print", domain]).succeeded
        }
    }

    /// The manager has it running or is about to start it again.
    var isActive: Bool {
        switch kind {
        case .systemd:
            let word = ask(["is-active", Self.unitName]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return ["active", "activating", "reloading"].contains(word)
        case .launchd: return ask(["print", target]).succeeded
        }
    }

    // MARK: Changes

    /// Writes the definition and has the manager start it at every login. Does not start it now.
    func install() throws {
        if FileManager.default.fileExists(atPath: file.path), !isInstalled {
            throw Delegates.DelegateError.startFailed("\(file.path) exists and was not written by Spillover; move it away first")
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SafeFS.writeAtomic(Data(definition.utf8), to: file, mode: 0o644)
        switch kind {
        case .systemd:
            try must(["daemon-reload"])
            try must(["enable", Self.unitName])
        case .launchd:
            // Someone may have switched it off with `launchctl disable`.
            _ = ask(["enable", target])
        }
    }

    func start() throws {
        switch kind {
        case .systemd: try must(["start", Self.unitName])
        case .launchd:
            if isActive {
                _ = ask(["kickstart", target])
                return
            }
            // Right after a bootout launchd can refuse a bootstrap for a moment.
            var result = ask(["bootstrap", domain, file.path])
            for _ in 0..<10 where !result.succeeded {
                if isActive { return }
                Thread.sleep(forTimeInterval: 0.5)
                result = ask(["bootstrap", domain, file.path])
            }
            guard result.succeeded || isActive else { throw failure(["bootstrap"], result) }
        }
    }

    /// Stops it until the next start or login; waits for it to be gone.
    func stop() {
        switch kind {
        case .systemd: _ = ask(["stop", Self.unitName])
        case .launchd:
            _ = ask(["bootout", target])
            for _ in 0..<50 where isActive { Thread.sleep(forTimeInterval: 0.5) }
        }
    }

    /// Takes the definition away (after `stop`).
    func remove() throws {
        guard isInstalled else { return }
        if kind == .systemd { try must(["disable", Self.unitName]) }
        try FileManager.default.removeItem(at: file)
        if kind == .systemd { _ = ask(["daemon-reload"]) }
    }

    // MARK: Internals

    private var domain: String { "gui/\(getuid())" }
    private var target: String { domain + "/" + Self.label }

    private func ask(_ args: [String]) -> CommandResult {
        var e = env.processEnv
        // `systemctl --user` finds its manager through this; a launch from an editor may lack it.
        let runtime = "/run/user/\(getuid())"
        if kind == .systemd, (e["XDG_RUNTIME_DIR"] ?? "").isEmpty, FileManager.default.fileExists(atPath: runtime) {
            e["XDG_RUNTIME_DIR"] = runtime
        }
        return runner.run(manager, (kind == .systemd ? ["--user"] : []) + args, env: e, timeout: 40)
    }

    private func must(_ args: [String]) throws {
        let result = ask(args)
        guard result.succeeded else { throw failure(args, result) }
    }

    private func failure(_ args: [String], _ result: CommandResult) -> Delegates.DelegateError {
        let why = Redaction.scrub(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        return .startFailed("\((manager as NSString).lastPathComponent) \(args.joined(separator: " ")): "
            + (why.isEmpty ? "exit \(result.status)" : String(why.suffix(300))))
    }
}
