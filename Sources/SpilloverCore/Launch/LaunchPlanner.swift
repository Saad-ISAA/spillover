import Foundation

public struct LaunchRequest: Sendable {
    public var mode: LaunchMode
    public var cwd: String
    public var args: [String]
    public var environment: [String: String]
    /// The program that started the launcher (an editor's extension host), when known.
    public var parentExecutable: String?

    public init(
        mode: LaunchMode, cwd: String, args: [String], environment: [String: String], parentExecutable: String? = nil
    ) {
        self.mode = mode
        self.cwd = cwd
        self.args = args
        self.environment = environment
        self.parentExecutable = parentExecutable
    }
}

public struct LaunchPlan: Equatable, Sendable {
    public var executable: String
    public var args: [String]
    public var environment: [String: String]
    /// Arguments Spillover adds to Claude's own (which are passed on unchanged).
    public var extraArgs: [String] = []
    /// Where in `args` the extra arguments go: after Claude's own options, never in front of
    /// them (an option that takes several values would read the next argument as one of them).
    public var extraArgsIndex: Int
    /// How many of the launcher's own arguments are not passed on: 1 when an editor named its
    /// Claude binary first (that binary is `executable`, not one of Claude's arguments).
    public var skippedLeadingArgs: Int

    public init(
        executable: String, args: [String], environment: [String: String], extraArgs: [String] = [],
        extraArgsIndex: Int? = nil, skippedLeadingArgs: Int = 0
    ) {
        self.executable = executable
        self.args = args
        self.skippedLeadingArgs = skippedLeadingArgs
        self.environment = environment
        self.extraArgs = extraArgs
        self.extraArgsIndex = extraArgsIndex ?? args.count
    }

    /// The argument list Claude receives.
    public var fullArgs: [String] {
        var all = args
        all.insert(contentsOf: extraArgs, at: min(max(extraArgsIndex, 0), args.count))
        return all
    }
}

public enum LaunchDecision: Equatable, Sendable {
    case exec(LaunchPlan, Resolution)
    /// Do not start Claude; print `message` to stderr and exit non-zero.
    case refuse(String)
}

/// Turns "someone wants to start Claude in this folder" into an exact process to exec. Pure apart
/// from reading the registries and writing the launch log, so it is fully testable.
///
/// Policy:
/// - Folder with a route that can be honoured -> that profile's environment.
/// - Folder with no route (or no routes at all) -> environment untouched (the Default account).
/// - Anything that stops a route being honoured -> refuse. Never silently use another account.
/// - `SPILLOVER_BYPASS=1` is the documented emergency exit: skip routing, run Claude as-is.
public struct LaunchPlanner {
    private let env: SBEnvironment
    private let resolver: Resolver
    private let locator: RealClaudeLocator
    private let log: LaunchLog
    /// Runs the gateway's health check for chats in a tier's folder (tests give their own).
    private let runner: CommandRunning

    public init(env: SBEnvironment, runner: CommandRunning = SystemCommandRunner()) {
        self.env = env
        self.resolver = Resolver(env: env)
        self.locator = RealClaudeLocator(env: env)
        self.log = LaunchLog(env: env)
        self.runner = runner
    }

    public func plan(_ request: LaunchRequest) -> LaunchDecision {
        let bypass = request.environment["SPILLOVER_BYPASS"] == "1"
        let conversation = bypass ? nil : ConversationID.from(args: request.args)
        let profiles = (try? ProfileStore(env: env).all()) ?? [Profile.builtInDefault()]
        // A resumed chat in an Auto folder stays on the account that already has it, while it has room.
        let holder = conversation.flatMap {
            ConversationStore(env: env).home(id: $0, cwd: request.cwd, among: profiles)?.id
        }
        let resolution: Resolution = bypass ? .unrouted : resolver.resolve(cwd: request.cwd, preferring: holder)

        if case .refused(let refusal) = resolution {
            log.append(
                mode: request.mode, cwd: request.cwd, profile: "-",
                outcome: "refused:\(refusal.code.rawValue)")
            return .refuse(
                "spillover: \(refusal.message)\n(Set SPILLOVER_BYPASS=1 to run Claude without routing.)")
        }

        // Editors call the wrapper as `<launcher> <their Claude binary> <Claude's arguments>`, the
        // way `exec "$@"` would run it. That binary is the one to run (the exact version the
        // extension expects), and it is not one of Claude's arguments: left in, Claude reads it as
        // a prompt, so a command such as `claude edit-chrome-settings --json` fails.
        let editorBinary = Self.editorBinary(request).flatMap { locator.accepts($0) ? $0 : nil }
        let claudeArgs = editorBinary == nil ? request.args : Array(request.args.dropFirst())
        guard
            let executable = editorBinary
                ?? locator.locate(mode: request.mode, baseEnv: request.environment, parentExecutable: request.parentExecutable)
        else {
            log.append(mode: request.mode, cwd: request.cwd, profile: "-", outcome: "refused:noClaude")
            return .refuse(
                "spillover: could not find the Claude executable. Install Claude Code or set SPILLOVER_REAL_CLAUDE."
            )
        }

        var environment = request.environment
        // Started from inside a tier's chat: this folder's own setting decides, not that chat's.
        if !bypass { Delegates.leaveGateway(&environment) }
        // Inherited from a chat's own shell, the mark would name an account this chat may not run on.
        environment[Delegates.chatAccountKey] = nil
        var profileID = "-"
        var outcome = bypass ? "bypass" : "unrouted"
        var target = Profile.builtInDefault()
        if case .routed(let profile, let route) = resolution {
            // A folder assigned to an account at a cap the user set starts no chats on it until
            // that window resets (Auto folders never pick such an account; commands still run).
            if route.profileId != Profile.autoID, Self.isChat(claudeArgs, mode: request.mode),
                let window = AutoPolicyStore(env: env).current().capReached(UsageStore(env: env).load(profileId: profile.id))
            {
                log.append(mode: request.mode, cwd: request.cwd, profile: profile.id, outcome: "refused:capped")
                return .refuse(Self.cappedMessage(profile, window))
            }
            environment = ProfileEnvironment.apply(profile, to: environment)
            profileID = profile.id
            outcome = route.profileId == Profile.autoID ? "routed:auto" : "routed"
            target = profile
        }
        // A folder set to a tier may start its chats on one of the owner's Claude accounts first
        // (`TierAccounts`): its own, or any switched-on one. On another account than the folder's,
        // the chat is marked as that account's, so it is never moved back as misplaced, and its
        // history is handed to that account like any chat's.
        // *Any account* applies to new chats only: a resumed or continued conversation is never
        // given a newly picked account. It stays on the account that holds its history (marked as
        // that account's chat when that is not the folder's), and otherwise reads as *own*.
        // In a folder whose Auto is limited to some accounts, neither goes outside them.
        var limit: [String]?
        if case .routed(_, let route) = resolution { limit = route.autoAccounts }
        let folderChoice = bypass ? nil : FolderModels(env: env).choice(for: request.cwd)
        var tierAccount: Profile?
        var accountsChoice = folderChoice?.accounts ?? .own
        if accountsChoice == .any, Self.picksUpConversation(request.args, holder: holder) {
            accountsChoice = .own
            if Self.isChat(claudeArgs, mode: request.mode), case .tier? = folderChoice?.model,
                let holder, holder != target.id, limit?.contains(holder) != false, let held = profiles.first(where: { $0.id == holder })
            {
                environment = ProfileEnvironment.apply(held, to: environment)
                environment[Delegates.chatAccountKey] = held.id
                profileID = held.id
                target = held
            }
        }
        if !bypass, Self.isChat(claudeArgs, mode: request.mode), case .tier(let tier)? = folderChoice?.model,
            let picked = Delegates(env: env, runner: runner).chatAccount(
                tier: tier, folderAccount: target, accounts: accountsChoice, environment: request.environment, limit: limit)
        {
            tierAccount = picked
            if picked.id != target.id {
                environment = ProfileEnvironment.apply(picked, to: environment)
                environment[Delegates.chatAccountKey] = picked.id
                profileID = picked.id
                target = picked
            }
        }
        if let conversation {
            outcome += handOff(conversation, cwd: request.cwd, to: target, among: profiles)
            // A chat Spillover was asked to move here: the person already chose the account, so
            // Claude does not ask again whether to continue it on this login.
            if MoveConsents(env: env).allows(conversation, on: target.id) {
                environment[MoveConsents.accountDialogKey] = "1"
                outcome += "+moved"
            }
        }
        // An account that shares MCP servers gets them for chats (not for commands such as
        // `claude auth status` or `claude edit-chrome-settings`), unless the launch asks for its own
        // servers alone (`--strict-mcp-config`). A launch that brings its own `--mcp-config` (Orca
        // gives a bot its own tools that way) still gets them: Claude merges every config it is
        // given. One `--opt=value` token at the end (before a `--`), so it can neither take nor
        // give up a neighbouring argument.
        var extraArgs: [String] = []
        // The ops bot's chats get Spillover's own tools alone, whatever else is on here (`OpsLimit`).
        let opsBot = !bypass && Self.isChat(claudeArgs, mode: request.mode) && OpsLimit.applies(to: request.cwd, env: env)
        if opsBot {
            guard let limit = OpsLimit.arguments(for: claudeArgs) else {
                log.append(mode: request.mode, cwd: request.cwd, profile: profileID, outcome: "refused:ops-bot-tools")
                return .refuse("spillover: this is the ops bot's folder, where a chat has only Spillover's tools. Start it without --tools.")
            }
            extraArgs += limit
            outcome += "+ops-limit" + (OpsLimit.leavesOutSettings(claudeArgs) ? "+settings-file-left-out" : "")
        }
        if !opsBot, Self.isChat(claudeArgs, mode: request.mode), !claudeArgs.contains("--strict-mcp-config") {
            // Shared plugins are turned on as they are in the account they come from.
            if ProfileSharing(env: env).syncPluginSwitches(for: target) { outcome += "+plugins" }
            if let mcp = ProfileSharing(env: env).sharedMcpConfig(for: target) {
                extraArgs.append("--mcp-config=\(mcp.path)")
                outcome += "+mcp"
            }
            // Servers signed in once for the machine (McpLogins), on every account.
            if !bypass, let logins = McpLogins(env: env).chatConfig(for: request.cwd) {
                extraArgs.append("--mcp-config=\(logins.path)")
                outcome += "+mcplogins"
            }
        }
        // A new chat in a Herdr terminal gets its id from the start, so Spillover can find it later
        // to resume it after a limit or move it (only with Herdr turned on in Setup).
        if !bypass, conversation == nil, request.mode == .shellShim,
            Herdr.terminal(in: request.environment) != nil, Self.startsNewChat(claudeArgs),
            AutoPolicyStore(env: env).current().herdr
        {
            extraArgs.append("--session-id=\(UUID().uuidString.lowercased())")
            outcome += "+herdr"
        }
        // The model set for the folder (`FolderModels`). The last --model wins, so it replaces the
        // one Orca or an editor passes; one typed in a terminal can't be told from those, and is
        // replaced too (`/model` inside the chat still works).
        if !bypass, Self.isChat(claudeArgs, mode: request.mode) {
            var model: String?
            switch folderChoice?.model ?? .usual {
            case .claude(let pinned):
                model = pinned.rawValue
                outcome += "+model:\(pinned.rawValue)"
            case .tier(let tier) where tierAccount != nil:
                let m = Delegates(env: env, runner: runner).accountModel(tier)
                model = m.rawValue
                outcome += "+account:\(m.rawValue)" + (environment[Delegates.chatAccountKey] != nil ? "+other-account" : "")
            case .tier(let tier):
                switch Delegates(env: env, runner: runner).openChat(tier: tier, folder: request.cwd) {
                case .gateway(let name, let variables):
                    // Nothing of the account's own keys goes to the gateway, or past it.
                    for key in ["ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_CUSTOM_HEADERS"] { environment[key] = nil }
                    environment.merge(variables) { $1 }
                    model = name
                    outcome += "+gateway"
                case .claude(let fallback, _, let note):
                    model = fallback.rawValue
                    outcome += "+\(note)"
                }
            case .usual:
                model = modelAfterGateway(args: claudeArgs, conversation: conversation, cwd: request.cwd, account: target, environment: environment)
                if model != nil { outcome += "+model-reset" }
            }
            if let model { extraArgs.append("--model=\(model)") }
        }
        // The tool servers the folder leaves out. The ops bot has its own settings and no other server.
        if !bypass, !opsBot, Self.isChat(claudeArgs, mode: request.mode),
            let names = FolderServers(env: env).choice(for: request.cwd)?.leaveOut, !names.isEmpty
        {
            switch LeftOutServers.argument(leavingOut: names, args: claudeArgs, cwd: request.cwd, executable: executable, env: env) {
            case .success(let argument):
                extraArgs.append(argument)
                outcome += LeftOutServers.startedWithout
            case .failure(let failure): outcome += LeftOutServers.startedWithAll + failure.obstacle.rawValue
            }
        }
        log.append(mode: request.mode, cwd: request.cwd, profile: profileID, outcome: outcome)
        return .exec(
            LaunchPlan(
                executable: executable, args: claudeArgs, environment: environment, extraArgs: extraArgs,
                extraArgsIndex: claudeArgs.firstIndex(of: "--") ?? claudeArgs.count,
                skippedLeadingArgs: editorBinary == nil ? 0 : 1),
            resolution)
    }

    /// The model for a chat that comes back from a tier to "Claude as usual", or nil when nothing
    /// is needed. Claude resumes a conversation on the model it last used unless it is given one,
    /// and a restart in Herdr passes the old `--model` on: either would ask the account for a model
    /// only the gateway has. The chat then gets the account's own model setting, else Claude's default.
    private func modelAfterGateway(
        args: [String], conversation: String?, cwd: String, account: Profile, environment: [String: String]
    ) -> String? {
        // Claude's own names can be served by the gateway too; those the account knows.
        let gateway = Set(Delegates(env: env).config().models.filter { !$0.hasPrefix("claude") })
        guard !gateway.isEmpty, environment["ANTHROPIC_BASE_URL"] == nil else { return nil }
        let last: String?
        if let given = Self.modelArgument(args) {
            last = given
        } else {
            guard environment["ANTHROPIC_MODEL"] == nil else { return nil }
            let store = ConversationStore(env: env)
            let continues = args.prefix { $0 != "--" }.contains { $0 == "-c" || $0 == "--continue" }
            let file = conversation.flatMap { store.transcript(id: $0, cwd: cwd, in: account) }
                ?? (continues ? store.newestTranscript(cwd: cwd, in: account) : nil)
            last = file.flatMap(ConversationActivity.lastModel)
        }
        guard let last, gateway.contains(last) else { return nil }
        let file = ConversationStore(env: env).configDir(for: account).appendingPathComponent("settings.json")
        let settings = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any] ?? [:]
        guard (settings["env"] as? [String: Any])?["ANTHROPIC_BASE_URL"] == nil else { return nil }
        let own = (settings["model"] as? String).flatMap { $0.isEmpty || gateway.contains($0) ? nil : $0 }
        return own ?? "default"
    }

    /// The model Claude's own arguments name (the last one wins).
    static func modelArgument(_ args: [String]) -> String? {
        var model: String?
        var i = 0
        while i < args.count, args[i] != "--" {
            if args[i].hasPrefix("--model=") {
                model = String(args[i].dropFirst("--model=".count))
            } else if args[i] == "--model", i + 1 < args.count {
                i += 1
                model = args[i]
            }
            i += 1
        }
        return model
    }

    static func cappedMessage(_ profile: Profile, _ window: UsageWindow) -> String {
        let reset = DateFormatter.localizedString(from: window.resetsAt, dateStyle: .short, timeStyle: .short)
        let which = window.kind == .sevenDay ? "weekly" : "5-hour"
        return """
            spillover: \(profile.displayName) has reached the \(which) cap you set for it, so chats in this folder \
            pause until that window resets (\(reset)); Spillover resumes them then. To continue now, assign \
            the folder to another account or to Auto in Spillover, or raise the cap under Accounts.
            """
    }

    /// The Claude binary an editor names as the wrapper's first argument, if it did.
    static func editorBinary(_ request: LaunchRequest) -> String? {
        guard request.mode == .editorWrapper, let first = request.args.first, first.hasPrefix("/"),
            (first as NSString).lastPathComponent.hasPrefix("claude")
        else { return nil }
        return first
    }

    /// A chat, as opposed to a command. Editors start chats with options only; any leading word
    /// is a command (`edit-chrome-settings`, `auth`, …). In a terminal a leading word can also be
    /// a prompt, so only the known commands count there.
    /// An interactive chat started fresh: only options, none that picks or continues a
    /// conversation, prints and exits, or asks for help or the version. A first word that is not
    /// an option (a prompt or a command such as `mcp`) is left alone.
    static func startsNewChat(_ args: [String]) -> Bool {
        let blocked: Set<String> = ["-c", "--continue", "-r", "--resume", "--session-id", "-p", "--print",
                                    "-h", "--help", "-v", "--version", "--fork-session", "--from-pr",
                                    "--cloud", "--teleport"]
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--" { break }
            guard a.hasPrefix("-") else { return false }
            let parts = a.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0])
            if blocked.contains(name) { return false }
            // The words after an option that takes a value are its value, not a prompt.
            if parts.count == 1 {
                if oneValueOptions.contains(name) {
                    i += 1
                } else if optionalValueOptions.contains(name) {
                    if i + 1 < args.count, !args[i + 1].hasPrefix("-") { i += 1 }
                } else if listValueOptions.contains(name) {
                    while i + 1 < args.count, !args[i + 1].hasPrefix("-") { i += 1 }
                }
            }
            i += 1
        }
        return isChat(args, mode: .shellShim)
    }

    /// Claude's options that take exactly one value (`--model opus`).
    static let oneValueOptions: Set<String> = [
        "--agent", "--agents", "--append-system-prompt", "--append-system-prompt-file", "--system-prompt",
        "--system-prompt-file", "--system-prompt-snapshot", "--autocompact", "--debug-file", "--effort",
        "--environment", "--fallback-model", "--input-format", "--json-schema", "--max-budget-usd", "--max-turns",
        "--model", "-n", "--name", "--output-format", "--permission-mode", "--permission-prompts", "--plugin-dir",
        "--plugin-url", "--remote-control-session-name-prefix", "--setting-sources", "--settings",
    ]
    /// Options whose value may be left out: a next word that is not an option is theirs.
    static let optionalValueOptions: Set<String> = ["-d", "--debug", "--prompt-suggestions", "--remote-control", "-w", "--worktree"]
    /// Options that take a list: every next word up to the next option is theirs.
    static let listValueOptions: Set<String> = [
        "--add-dir", "--allowedTools", "--allowed-tools", "--disallowedTools", "--disallowed-tools", "--betas", "--file",
        "--mcp-config", "--tools",
    ]

    /// Whether a launch picks up a conversation that already exists: one whose history an account
    /// holds, or `--continue`, `--resume` (with or without an id) and their kin.
    static func picksUpConversation(_ args: [String], holder: String?) -> Bool {
        if holder != nil { return true }
        let resuming: Set<String> = ["-c", "--continue", "-r", "--resume", "--fork-session", "--from-pr", "--teleport"]
        return args.prefix { $0 != "--" }.contains {
            resuming.contains(String($0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)[0]))
        }
    }

    static func isChat(_ args: [String], mode: LaunchMode) -> Bool {
        if mode == .editorWrapper, let first = args.first, !first.hasPrefix("-") { return false }
        return SessionScanner.isChat(argv: args)
    }

    /// A resumed conversation must exist in the account it starts on: copy the newest copy there
    /// (a chat moved to another account keeps its context). Never blocks the launch.
    private func handOff(_ conversation: String, cwd: String, to target: Profile, among profiles: [Profile]) -> String {
        do {
            switch try ConversationStore(env: env).ensure(id: conversation, cwd: cwd, target: target, among: profiles) {
            case .current: return ""
            case .copied(let from, let keptBackup): return "+handoff:\(from)" + (keptBackup ? "+backup" : "")
            }
        } catch {
            // Claude still starts; say why the earlier history may be missing.
            FileHandleWarning.write(
                "spillover: could not bring this conversation's history to '\(target.id)': \(error.localizedDescription)")
            return "+handoff-failed"
        }
    }
}

/// Launcher warnings go to stderr, which the editor shows in its Claude output log.
enum FileHandleWarning {
    static func write(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
}
