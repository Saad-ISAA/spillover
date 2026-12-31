import Foundation

public struct HealthCheck: Equatable, Sendable, Identifiable {
    public enum Status: String, Sendable { case ok, warning, failure, info }

    public let id: String
    public let title: String
    public let status: Status
    public let detail: String
}

/// Read-only health checks: permissions, registry integrity, routing references, editor
/// integration, extension contract, shell shim and Keychain slots. Never changes anything.
public struct Doctor {
    private let env: SBEnvironment
    private let keychain: KeychainProbe?

    /// Pass `keychain: nil` to skip Keychain checks (tests, or when the user opts out).
    public init(env: SBEnvironment, keychain: KeychainProbe? = KeychainProbe()) {
        self.env = env
        self.keychain = keychain
    }

    public func run() -> [HealthCheck] {
        var checks: [HealthCheck] = []
        checks += permissionChecks()
        let (profileChecks, profiles) = registryChecks()
        checks += profileChecks
        checks += routeChecks(profiles: profiles)
        if let problem = FolderModels(env: env).problem {
            checks.append(
                HealthCheck(
                    id: "folder-models", title: "Folder models", status: .failure,
                    detail: "folder-models.json can't be used (\(problem)). Until it is fixed or removed, every folder runs Claude as usual."))
        }
        if let problem = FolderServers(env: env).problem {
            checks.append(
                HealthCheck(
                    id: "folder-servers", title: "Tool servers", status: .warning,
                    detail: "\(FolderServers.fileName) can't be used (\(problem)). Until it is fixed or removed, chats start with every tool server."))
        }
        checks += LeftOutServers.problems(env: env).map {
            HealthCheck(
                id: "folder-servers:\($0.folder)", title: "Tool servers in \($0.folder)", status: .warning,
                detail: "The last chat there started with every tool server, because \($0.why).")
        }
        checks += editorChecks()
        checks += shimChecks()
        checks += loginChangeChecks(profiles: profiles)
        #if os(Linux)
        // No Keychain on Linux: logins live in each account's credential file.
        if keychain != nil { checks += loginFileChecks(profiles: profiles) }
        #else
        if let keychain { checks += keychainChecks(profiles: profiles, probe: keychain) }
        #endif
        return checks
    }

    // MARK: Checks

    /// Accounts that started holding another Claude login (read-only: what `LoginWatch` noted).
    private func loginChangeChecks(profiles: [Profile]) -> [HealthCheck] {
        let ids = Set(profiles.map(\.id))
        return LoginWatch(env: env).pending().filter { ids.contains($0.profileId) }.map { c in
            HealthCheck(
                id: "login-change-\(c.profileId)", title: "Login of '\(c.profileId)'", status: .warning,
                detail: "changed from \(c.from.label) to \(c.to.label). If that is wrong, log it in again "
                    + "(spillover profile login \(c.profileId)); if it is right: spillover profile login-ok \(c.profileId)")
        }
    }

    private func permissionChecks() -> [HealthCheck] {
        let paths = env.paths
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.root.path) else {
            return [
                HealthCheck(
                    id: "root", title: "Spillover folder", status: .info,
                    detail: "Not created yet (\(paths.root.path)).")
            ]
        }
        var out: [HealthCheck] = []
        let sensitive = [paths.root, paths.routesFile, paths.chosenAccountsFile, paths.profilesFile, paths.binDir, paths.launcher]
        for url in sensitive where fm.fileExists(atPath: url.path) {
            let name = url.lastPathComponent
            if !SafeFS.isOwnedByCurrentUser(url) {
                out.append(
                    HealthCheck(
                        id: "perm.\(name)", title: "Ownership of \(name)", status: .failure,
                        detail: "\(url.path) is not owned by you. Launches are refused until fixed."))
            } else if SafeFS.isWritableByOthers(url) {
                out.append(
                    HealthCheck(
                        id: "perm.\(name)", title: "Permissions of \(name)", status: .failure,
                        detail: "\(url.path) is writable by other users. Fix: chmod go-w \(url.path)"))
            }
        }
        if out.isEmpty {
            out.append(
                HealthCheck(
                    id: "perm", title: "File permissions", status: .ok,
                    detail: "Spillover files are owner-only."))
        }
        return out
    }

    private func registryChecks() -> ([HealthCheck], [Profile]) {
        do {
            let profiles = try ProfileStore(env: env).all()
            var out = [
                HealthCheck(
                    id: "profiles", title: "Profiles", status: .ok,
                    detail: "\(profiles.count) profile(s) including Default.")
            ]
            for p in profiles where !p.isDefault {
                guard let dir = p.configDir else { continue }
                if !FileManager.default.fileExists(atPath: dir) {
                    out.append(
                        HealthCheck(
                            id: "profile.\(p.id).dir", title: "Profile \(p.displayName)", status: .failure,
                            detail: "Directory missing: \(dir). Folders routed to it will refuse to start."))
                } else if SafeFS.isAccessibleByOthers(URL(fileURLWithPath: dir)) {
                    out.append(
                        HealthCheck(
                            id: "profile.\(p.id).perm", title: "Profile \(p.displayName)", status: .warning,
                            detail: "\(dir) is readable by other users. Suggested: chmod 700 \(dir)"))
                }
            }
            return (out, profiles)
        } catch {
            return (
                [
                    HealthCheck(
                        id: "profiles", title: "Profiles", status: .failure,
                        detail: error.localizedDescription)
                ], [Profile.builtInDefault()]
            )
        }
    }

    private func autoChecks(routes: [Route]) -> [HealthCheck] {
        guard routes.contains(where: { $0.profileId == Profile.autoID }) else { return [] }
        switch AutoPolicyStore(env: env).load() {
        case .loaded(let p):
            let resolver = Resolver(env: env)
            return [HealthCheck(
                id: "auto", title: "Auto", status: .ok,
                detail: "Auto folders move on at \(Int(p.threshold))%; open chats \(p.moveOpenChats ? "move" : "stay") when an account runs low.")]
                + routes.filter { $0.autoAccounts != nil }.compactMap { resolver.autoAccounts(cwd: $0.folder) }
                .filter { !$0.notes.isEmpty }.map {
                    HealthCheck(
                        id: "auto-accounts:\($0.folder)", title: "Auto in \($0.folder)", status: $0.usable.isEmpty ? .failure : .warning,
                        detail: $0.notes.joined(separator: " "))
                }
        case .corrupt(let why), .insecure(let why):
            return [HealthCheck(
                id: "auto", title: "Auto", status: .failure,
                detail: "auto.json cannot be used (\(why)). Claude refuses to start in Auto folders.")]
        }
    }

    private func routeChecks(profiles: [Profile]) -> [HealthCheck] {
        switch RouteStore(env: env).load() {
        case .missing:
            return [
                HealthCheck(
                    id: "routes", title: "Routes", status: .info,
                    detail: "No folders assigned yet; every folder uses the Default account.")
            ]
        case .corrupt(let why):
            return [
                HealthCheck(
                    id: "routes", title: "Routes", status: .failure,
                    detail: "routes.json is unreadable (\(why)). Routed launches are refused.")
            ]
        case .insecure(let why):
            return [HealthCheck(id: "routes", title: "Routes", status: .failure, detail: why)]
        case .loaded(let routes):
            let ids = Set(profiles.map(\.id))
            var out = [
                HealthCheck(
                    id: "routes", title: "Routes", status: .ok, detail: "\(routes.count) folder(s) assigned.")
            ]
            out += autoChecks(routes: routes)
            if let note = ShellShim(env: env).outdatedLauncherNote() {
                out.append(HealthCheck(id: "launcher-outdated", title: "Launcher", status: .failure, detail: note))
            }
            for r in routes where !ids.contains(r.profileId) && r.profileId != Profile.autoID {
                out.append(
                    HealthCheck(
                        id: "route.\(r.folder)", title: "Route \(r.folder)", status: .failure,
                        detail: "Points at missing profile '\(r.profileId)'; launches there are refused."))
            }
            for r in routes where !FileManager.default.fileExists(atPath: r.folder) {
                out.append(
                    HealthCheck(
                        id: "route.\(r.folder).missing", title: "Route \(r.folder)", status: .warning,
                        detail: "Folder no longer exists."))
            }
            return out
        }
    }

    private func editorChecks() -> [HealthCheck] {
        var out: [HealthCheck] = []
        let installer = VSCodeInstaller(env: env)
        let editors = Editor.installed(env: env)
        if editors.isEmpty {
            out.append(
                HealthCheck(
                    id: "editor", title: "Editors", status: .info,
                    detail: "No VS Code family editor found."))
        }
        for editor in editors {
            let status = installer.status(of: editor)
            let check: HealthCheck
            switch status {
            case .installed:
                check = HealthCheck(
                    id: "editor.\(editor.rawValue)", title: editor.displayName, status: .ok,
                    detail: "Claude panel sessions are routed by Spillover.")
            case .notInstalled:
                check = HealthCheck(
                    id: "editor.\(editor.rawValue)", title: editor.displayName, status: .info,
                    detail: "Not connected. Run `spillover install --editor \(editor.rawValue)`.")
            case .otherWrapper(let value):
                check = HealthCheck(
                    id: "editor.\(editor.rawValue)", title: editor.displayName, status: .warning,
                    detail: "Another wrapper is configured: \(value)")
            case .editorNotFound:
                continue
            }
            out.append(check)
        }

        let contract = ExtensionContract.check(editor: .code, env: env)
        // The extension checks are about VS Code's Claude panel following folders. While VS Code
        // is not connected they are only facts, never a pass or a problem: someone who works in
        // terminals is not told a panel they do not route is fine or broken.
        guard case .installed = installer.status(of: .code) else {
            if contract.finding != .extensionNotFound {
                out.append(
                    HealthCheck(
                        id: "extension", title: "Claude Code extension \(contract.extensionVersion ?? "")",
                        status: .info,
                        detail: contract.finding == .wrapperSettingMissing
                            ? "Installed in VS Code. This version has no wrapper setting, so VS Code cannot be connected."
                            : "Installed in VS Code. Its chats follow your folders once VS Code is connected in Setup."))
            }
            return out
        }
        if contract.finding != .extensionNotFound {
            out.append(
                HealthCheck(
                    id: "extension-reopen", title: "Moving open chats",
                    status: contract.reopensChats ? .ok : .warning,
                    detail: contract.reopensChats
                        ? "This extension version reopens chats from a link, so open chats can move to another account."
                        : "This extension version does not reopen chats from a link. New chats still start on the folder's account; open chats keep theirs until you start a new chat or reload the window."))
        }
        switch contract.finding {
        case .ok:
            out.append(
                HealthCheck(
                    id: "extension", title: "Claude Code extension \(contract.extensionVersion ?? "")",
                    status: .ok, detail: "Wrapper setting present (machine scope)."))
        case .extensionNotFound:
            out.append(
                HealthCheck(
                    id: "extension", title: "Claude Code extension", status: .info,
                    detail: "Not installed in VS Code."))
        case .wrapperSettingMissing:
            out.append(
                HealthCheck(
                    id: "extension", title: "Claude Code extension \(contract.extensionVersion ?? "")",
                    status: .failure,
                    detail: "This version no longer exposes claudeCode.claudeProcessWrapper; panel routing will not work."))
        case .wrapperScopeChanged(let scope):
            out.append(
                HealthCheck(
                    id: "extension", title: "Claude Code extension \(contract.extensionVersion ?? "")",
                    status: .warning,
                    detail: "Wrapper setting scope is now '\(scope)'. Routing from user settings still applies."))
        }
        return out
    }

    private func shimChecks() -> [HealthCheck] {
        let shim = ShellShim(env: env)
        let rc = shim.defaultRCFiles().first
        let launcherOK = shim.isLauncherInstalled
        let rcOK = rc.map(RCFile.hasBlock(at:)) ?? false
        let detail: String
        let status: HealthCheck.Status
        switch (launcherOK, rcOK) {
        case (true, true):
            status = .ok
            detail = "`claude` in new terminals follows your routes."
        case (true, false):
            status = .info
            detail = "Launcher installed; terminals not connected. Run `spillover install --shell`."
        case (false, _):
            status = .info
            detail = "Not connected. Run `spillover install --shell`."
        }
        return [HealthCheck(id: "shell", title: "Terminals", status: status, detail: detail)]
    }

    /// Linux login checks: each profile's credential file exists and is not empty. Only file
    /// attributes are read (see `CredentialFile`).
    func loginFileChecks(profiles: [Profile]) -> [HealthCheck] {
        var out: [HealthCheck] = []
        for p in profiles where !CredentialFile.loginExists(at: CredentialFile.url(for: p, paths: env.paths)) {
            out.append(
                HealthCheck(
                    id: "login.\(p.id)", title: "Login for \(p.displayName)", status: .warning,
                    detail: "No saved login found. Run `spillover profile login \(p.id)`."))
        }
        if out.isEmpty {
            out.append(
                HealthCheck(
                    id: "logins", title: "Logins", status: .ok,
                    detail: "Every profile has a saved login."))
        }
        return out
    }

    private func keychainChecks(profiles: [Profile], probe: KeychainProbe) -> [HealthCheck] {
        var out: [HealthCheck] = []
        var expected = Set<String>()
        for p in profiles {
            let service = KeychainSlot.serviceName(forConfigDir: p.configDir)
            expected.insert(service)
            if !probe.itemExists(service: service) {
                out.append(
                    HealthCheck(
                        id: "keychain.\(p.id)", title: "Login for \(p.displayName)", status: .warning,
                        detail: "No saved login found. Use “Log in” for this profile."))
            }
        }
        let orphans = probe.claudeServices().filter { !expected.contains($0) }
        if !orphans.isEmpty {
            out.append(
                HealthCheck(
                    id: "keychain.orphans", title: "Unused Claude logins in Keychain", status: .info,
                    detail:
                        "\(orphans.count) Keychain item(s) belong to no Spillover profile (often left by other tools or deleted folders). They can be removed in Keychain Access if unneeded."
                ))
        }
        if out.isEmpty {
            out.append(
                HealthCheck(
                    id: "keychain", title: "Logins", status: .ok,
                    detail: "Every profile has a saved login."))
        }
        return out
    }
}
