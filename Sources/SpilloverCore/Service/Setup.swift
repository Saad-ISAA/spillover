import Foundation

/// Installs and removes Spillover's hooks into the user's tools. Every step is explicit,
/// reversible, and reported; nothing here runs without the user asking for it.
public struct Setup {
    public struct Step: Equatable, Sendable {
        public let name: String
        public let ok: Bool
        public let detail: String
    }

    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    /// Copy `spillover-launch` and `spillover` from `executablesDir` (next to the running CLI or
    /// inside the app bundle) into `<root>/bin`, and create the `claude` shim link.
    public func installBinaries(from executablesDir: URL) -> [Step] {
        var steps: [Step] = []
        let shim = ShellShim(env: env)
        do {
            try shim.installLauncher(from: executablesDir.appendingPathComponent("spillover-launch"))
            steps.append(Step(name: "launcher", ok: true, detail: env.paths.launcher.path))
        } catch {
            steps.append(Step(name: "launcher", ok: false, detail: error.localizedDescription))
        }
        let cliSource = executablesDir.appendingPathComponent("spillover")
        let cliTarget = env.paths.binDir.appendingPathComponent("spillover")
        if FileManager.default.isExecutableFile(atPath: cliSource.path),
            cliSource.standardizedFileURL != cliTarget.standardizedFileURL
        {
            do {
                try SafeFS.writeAtomic(try Data(contentsOf: cliSource), to: cliTarget, mode: 0o755)
                steps.append(Step(name: "cli", ok: true, detail: cliTarget.path))
            } catch {
                steps.append(Step(name: "cli", ok: false, detail: error.localizedDescription))
            }
        }
        return steps
    }

    public func connectEditor(_ editor: Editor, force: Bool = false) -> Step {
        do {
            let record = try VSCodeInstaller(env: env).install(editor: editor, force: force)
            let backup = record.backupPath.map { " (backup: \($0))" } ?? ""
            return Step(name: "editor:\(editor.rawValue)", ok: true, detail: "connected\(backup)")
        } catch {
            return Step(name: "editor:\(editor.rawValue)", ok: false, detail: error.localizedDescription)
        }
    }

    public func disconnectEditor(_ editor: Editor) -> Step {
        do {
            let outcome = try VSCodeInstaller(env: env).uninstall(editor: editor)
            return Step(name: "editor:\(editor.rawValue)", ok: true, detail: "\(outcome)")
        } catch {
            return Step(name: "editor:\(editor.rawValue)", ok: false, detail: error.localizedDescription)
        }
    }

    public func connectShell() -> [Step] {
        let shim = ShellShim(env: env)
        return shim.defaultRCFiles().map { rc in
            do {
                try RCFile.install(block: shim.rcBlock(), at: rc)
                return Step(name: "shell", ok: true, detail: "updated \(rc.path) (open a new terminal)")
            } catch {
                return Step(name: "shell", ok: false, detail: error.localizedDescription)
            }
        }
    }

    public func disconnectShell() -> [Step] {
        ShellShim(env: env).defaultRCFiles().map { rc in
            do {
                try RCFile.uninstall(at: rc)
                return Step(name: "shell", ok: true, detail: "cleaned \(rc.path)")
            } catch {
                return Step(name: "shell", ok: false, detail: error.localizedDescription)
            }
        }
    }

    public func connectStatusline(for profile: Profile) -> Step {
        do {
            try StatuslineInstaller(env: env).install(for: profile)
            return Step(name: "statusline:\(profile.id)", ok: true, detail: "usage capture on")
        } catch {
            return Step(name: "statusline:\(profile.id)", ok: false, detail: error.localizedDescription)
        }
    }

    public func disconnectStatusline(for profile: Profile) -> Step {
        do {
            try StatuslineInstaller(env: env).uninstall(for: profile)
            return Step(name: "statusline:\(profile.id)", ok: true, detail: "restored")
        } catch {
            return Step(name: "statusline:\(profile.id)", ok: false, detail: error.localizedDescription)
        }
    }

    #if os(Linux)
    /// Linux: a systemd user timer that refreshes plan usage (see `UsageTimer`).
    public func connectUsageTimer(runner: CommandRunning = SystemCommandRunner()) -> [Step] {
        UsageTimer(env: env, runner: runner).install()
    }

    public func disconnectUsageTimer(runner: CommandRunning = SystemCommandRunner()) -> [Step] {
        UsageTimer(env: env, runner: runner).uninstall()
    }

    /// After an update: an installed usage timer runs this version's fallback-only refresh.
    public func refreshUsageTimer(runner: CommandRunning = SystemCommandRunner()) -> [Step] {
        UsageTimer(env: env, runner: runner).refreshIfInstalled()
    }

    /// Linux: the desktop app starts at login (see `LoginStart`). With `ifUnset`, only the
    /// packaged app's first run, and only when no choice is on record.
    public func connectLoginStart(app: String, ifUnset: Bool = false) -> [Step] {
        let start = LoginStart(env: env)
        if ifUnset { return start.applyDefault(app: app).map { [$0] } ?? [] }
        return [start.set(true, app: app)]
    }

    public func disconnectLoginStart() -> [Step] {
        [LoginStart(env: env).set(false, app: LoginStart.packagedApp)]
    }
    #endif

    /// After an update: the delegate gateway's service, when there is one, runs this version's
    /// launcher. Restarting it can take a while.
    public func refreshGateway() -> [Step] {
        do {
            guard try Delegates(env: env).refreshGatewayService() else { return [] }
            return [Step(name: "delegate gateway", ok: true, detail: "service updated and restarted")]
        } catch {
            return [Step(name: "delegate gateway", ok: false, detail: error.localizedDescription)]
        }
    }

    /// After an update: an ops bot set by an earlier version gets its model (`OpsBot.migrate`).
    public func updateOpsBot() -> [Step] {
        do {
            guard try OpsBot(env: env).migrate() else { return [] }
            return [Step(name: "ops bot", ok: true, detail: "its folder runs on \(OpsBot.model.title) now (spillover folder model <folder> to change it)")]
        } catch {
            return [Step(name: "ops bot", ok: false, detail: error.localizedDescription)]
        }
    }

    /// Undo everything Spillover installed. Profiles, logins and routes are kept.
    public func uninstallAll() -> [Step] {
        var steps: [Step] = []
        for editor in Editor.allCases where VSCodeInstaller(env: env).status(of: editor) == .installed {
            steps.append(disconnectEditor(editor))
        }
        steps += disconnectShell()
        for p in (try? ProfileStore(env: env).all()) ?? [] where StatuslineInstaller(env: env).isInstalled(for: p) {
            steps.append(disconnectStatusline(for: p))
        }
        #if os(Linux)
        steps += disconnectUsageTimer()
        steps += LoginStart(env: env).uninstall()
        #endif
        do {
            if try Delegates(env: env).uninstallGatewayService() {
                steps.append(Step(name: "delegate gateway", ok: true, detail: "stopped and removed its service"))
            }
        } catch {
            steps.append(Step(name: "delegate gateway", ok: false, detail: error.localizedDescription))
        }
        ShellShim(env: env).removeLauncher()
        try? FileManager.default.removeItem(at: env.paths.binDir.appendingPathComponent("spillover"))
        steps.append(Step(name: "binaries", ok: true, detail: "removed launcher, shim and CLI copy"))
        return steps
    }
}
