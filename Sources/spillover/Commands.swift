import Foundation
import SpilloverCore

struct Commands {
    let env: SBEnvironment
    let service: AppService

    init(env: SBEnvironment) {
        self.env = env
        self.service = AppService(env: env)
    }

    // MARK: status

    func status(_ args: Args) throws {
        let profiles = try service.allProfiles()
        let routes = (try? service.routes.routes()) ?? []
        let snapshots = service.usageSnapshots()

        if args.flag("json") {
            struct Row: Encodable {
                let id: String
                let name: String
                let configDir: String?
                let folders: [String]
                let usage: UsageSnapshot?
                /// On the Default row: MCP servers it sets for one folder only, which other accounts never get.
                let localMcpServers: [McpScopes.LocalServer]?
                /// On the Default row: folders with a model of their own, by path, whatever their account.
                let folderModels: [String: FolderModels.Report]?
                /// On the Default row: folders whose Auto is limited to some accounts, by path.
                let autoAccounts: [String: AutoAccounts]?
            }
            let local = McpScopes(env: env).local()
            let models = folderModels()
            let limited = try FrontEndCommands(service: service).routeList().compactMap(\.autoAccounts)
            try Out.json(
                profiles.map { p in
                    Row(
                        id: p.id, name: p.displayName, configDir: p.configDir,
                        folders: routes.filter { $0.profileId == p.id }.map(\.folder), usage: snapshots[p.id],
                        localMcpServers: p.isDefault ? local : nil,
                        folderModels: p.isDefault ? Dictionary(models, uniquingKeysWith: { a, _ in a }) : nil,
                        autoAccounts: p.isDefault ? Dictionary(limited.map { ($0.folder, $0) }, uniquingKeysWith: { a, _ in a }) : nil)
                })
            return
        }

        Out.line("Profiles")
        var rows: [[String]] = [["  ID", "NAME", "ACCOUNT", "PLAN", "USAGE", "FOLDERS"]]
        for p in profiles {
            var account = "-"
            var plan = "-"
            if !args.flag("offline") {
                switch service.authStatus(for: p) {
                case .success(let s) where s.loggedIn:
                    account = s.email.map(Redaction.email) ?? "logged in"
                    plan = s.planLabel ?? "-"
                case .success:
                    account = "not logged in"
                case .failure(let e):
                    account = e.localizedDescription
                }
            }
            let usage = snapshots[p.id].map { s in
                s.windows.filter { $0.kind != .spendLimit }
                    .map { "\($0.kind.shortLabel) \(Out.percent($0.effectivePercentage()))" }
                    .joined(separator: " ")
            } ?? "-"
            let folders = routes.filter { $0.profileId == p.id }.count
            rows.append(["  \(p.id)", p.displayName, account, plan, usage.isEmpty ? "-" : usage, "\(folders)"])
        }
        Out.table(rows)

        Out.line()
        Out.line("Assigned folders")
        if routes.isEmpty {
            Out.line("  none — every folder uses the Default account")
        } else {
            try printRoutes(indent: "  ")
        }

        Out.line()
        Out.line("Folder models")
        let store = FolderModels(env: env)
        let pinned = folderModels()
        if let problem = store.problem {
            Out.line("  folder-models.json can't be used (\(problem)), so every folder runs Claude as usual")
        } else if pinned.isEmpty {
            Out.line("  none — every folder runs Claude as usual")
        } else {
            Out.table(pinned.map { ["  \($0.0)", $0.1.summary] })
        }

        Out.line()
        Out.line("Setup")
        let installer = VSCodeInstaller(env: env)
        for editor in Editor.installed(env: env) {
            Out.line("  \(editor.displayName): \(describe(installer.status(of: editor)))")
        }
        let shim = ShellShim(env: env)
        let rcConnected = shim.defaultRCFiles().contains(where: RCFile.hasBlock(at:))
        Out.line("  Launcher: \(shim.isLauncherInstalled ? "installed" : "not installed")")
        if let note = shim.outdatedLauncherNote() { Out.line("  ! \(note)") }
        Out.line("  Terminals: \(rcConnected ? "connected" : "not connected")")
        let delegates = Delegates(env: env)
        let models = delegates.config().models.count
        Out.line("  Delegates: \(models) model(s), Let Claude delegate \(delegates.instructionsOn ? "on" : "off")")

        let local = McpScopes(env: env).local()
        if !local.isEmpty {
            Out.line()
            Out.line("MCP servers only one folder gets")
            local.forEach { Out.line("  \($0.hint).") }
            Out.line("  See: spillover mcp local")
        }
    }

    private func folderModels() -> [(String, FolderModels.Report)] {
        let store = FolderModels(env: env)
        return store.all().map { ($0.folder, store.report(for: $0.folder)) }
    }

    private func describe(_ status: InstallStatus) -> String {
        switch status {
        case .installed: return "connected"
        case .notInstalled: return "not connected"
        case .otherWrapper(let v): return "another wrapper is set (\(v))"
        case .editorNotFound: return "not found"
        }
    }

    // MARK: mcp

    func mcp(_ args: Args) throws {
        let logins = McpLogins(env: env)
        let sub = args.positional(1) ?? "list"
        func name() throws -> String {
            guard let n = args.positional(2) else { throw CLIError.usage("spillover mcp \(sub) <name>") }
            return n
        }
        switch sub {
        case "list":
            if args.flag("json") {
                struct Listing: Encodable { let servers: [McpLogins.Status]; let candidates: [McpLogins.Candidate] }
                try Out.json(Listing(servers: logins.status(), candidates: logins.candidates()))
                return
            }
            let servers = logins.status()
            if servers.isEmpty {
                Out.line("No MCP servers sign in through Spillover yet.")
            } else {
                Out.table([["NAME", "READY", "KIND", "FOLDERS", "ADDRESS"]]
                    + servers.map {
                        [$0.name, $0.signedIn ? "yes" : "no", $0.token ? "token" : "sign-in :\($0.port)", $0.everywhere ? "all" : "chosen", $0.address]
                    })
            }
            let candidates = logins.candidates()
            if !candidates.isEmpty {
                Out.line("\nIn your accounts' settings (spillover mcp share <id> [--as <name>] to give it to every account):")
                for c in candidates {
                    Out.line("  \(c.id)  \(c.name)  \(c.address)\(c.token ? "  (token)" : "")")
                    c.places.forEach { Out.line("            \($0)") }
                }
            }
        case "share":
            let s = try logins.share(try name(), as: args.option("as"))
            Out.line(s.usesToken
                ? "'\(s.name)' is now given to every account. Restart open chats to give them it."
                : "'\(s.name)' now signs in once for every account. Next: spillover mcp login \(s.name)")
        case "add":
            guard let url = args.positional(3) else { throw CLIError.usage("spillover mcp add <name> <https-url> [--token-stdin]") }
            var token: String? = nil
            if args.flag("token-stdin") {
                let t = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { throw CLIError.usage("Give the token on standard input.") }
                token = t
            }
            let s = try logins.add(name: try name(), url: url, token: token)
            Out.line(s.usesToken ? "Added '\(s.name)' with its token." : "Added '\(s.name)'. Next: spillover mcp login \(s.name)")
        case "export":
            // Holds tokens: only into a pipe or file, never onto the screen.
            guard isatty(STDOUT_FILENO) == 0 else {
                throw CLIError.usage("The export holds tokens: send it into a pipe or a file, e.g. spillover mcp export | ssh other-machine spillover mcp import")
            }
            let data = try logins.exportServers(Array(args.positionals.dropFirst(2)))
            FileHandle.standardOutput.write(data)
        case "folder":
            // Which servers a folder's chats get: --only a,b (exactly these), --on/--off against
            // the defaults, --reset to follow the parent folders and defaults again.
            let folder = try name()
            let list = { (o: String) in (args.option(o) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            if args.flag("reset") {
                try logins.setFolder(folder, on: [], off: [])
            } else if args.option("only") != nil || args.flag("none") {
                try logins.chooseFolder(folder, servers: list("only"))
            } else if args.option("on") != nil || args.option("off") != nil {
                try logins.setFolder(folder, on: list("on"), off: list("off"))
            }
            let on = logins.serverNames(for: folder)
            Out.line(on.isEmpty ? "Chats here get no Spillover MCP servers." : "Chats here get: " + on.joined(separator: ", "))
            if let own = logins.folderServers([folder]).first?.alsoOwn { Out.line(ToolServers.ownToo(own)) }
        case "everywhere":
            guard let value = args.positional(3), ["on", "off"].contains(value) else {
                throw CLIError.usage("spillover mcp everywhere <name> on|off")
            }
            try logins.setEverywhere(try name(), value == "on")
            Out.line(value == "on"
                ? "Every folder gets it, unless a folder turns it off."
                : "Only folders that turn it on get it: spillover mcp folder <folder> --on \(try name())")
        case "local":
            try mcpLocal(args)
        case "import":
            let added = try logins.importServers(FileHandle.standardInput.readDataToEndOfFile())
            Out.line(added.isEmpty ? "Nothing new to add." : "Added: " + added.joined(separator: ", "))
        case "login":
            let n = try name()
            Out.line("Signing '\(n)' in for every account. The sign-in page returns to this machine on port \(logins.servers().first { $0.name == n }?.port ?? 0).")
            let code = try logins.login(n, deviceCode: args.flag("device-code"))
            let ok = logins.status().first { $0.name == n }?.signedIn == true
            if ok {
                Out.line("Signed in. New chats on every account get '\(n)'; restart open chats to give them it.")
            } else {
                throw CLIError.failed("sign-in did not finish (exit \(code))")
            }
        case "rename":
            guard let newName = args.positional(3) else { throw CLIError.usage("spillover mcp rename <name> <new-name>") }
            try logins.rename(try name(), to: newName)
            Out.line("Renamed. Chats started from now on name its tools after '\(newName)'.")
        case "logout":
            try logins.logout(try name())
            Out.line("Forgot the sign-in.")
        case "remove":
            try logins.remove(try name(), forget: args.flag("forget"))
            Out.line("Removed. It's no longer given to chats.")
        default:
            throw CLIError.usage("spillover mcp list|share|add|login|rename|logout|remove|folder|everywhere|local|export|import")
        }
    }

    /// `spillover mcp local [--json]` lists the normal setup's folder-only servers (names, folders
    /// and kinds, never their settings); `--share <name> [--folder <path>] [--yes]` makes one
    /// reach other accounts, after asking.
    private func mcpLocal(_ args: Args) throws {
        let scopes = McpScopes(env: env)
        guard let name = args.option("share") else {
            let local = scopes.local()
            if args.flag("json") {
                try Out.json(local)
                return
            }
            if local.isEmpty {
                Out.line("Your normal setup has no MCP servers set for a single folder.")
                return
            }
            Out.table([["NAME", "KIND", "FOLDER", "SHARING"]]
                + local.map { [$0.name, $0.kind, $0.folder, $0.signsInOnce ? "signs in once, same folder" : "every folder"] })
            Out.line()
            local.forEach { Out.line($0.hint + ".") }
            Out.line("To give one to every account: spillover mcp local --share <name> [--folder <path>]")
            return
        }
        let server = try scopes.find(name, folder: args.option("folder"))
        Out.line(server.confirm)
        if !args.flag("yes") {
            guard isatty(STDIN_FILENO) != 0 else { throw CLIError.usage("Add --yes to go ahead.") }
            FileHandle.standardOutput.write(Data("Go ahead? [y/N] ".utf8))
            let answer = (readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            guard answer == "y" || answer == "yes" else {
                Out.line("Left as it is.")
                return
            }
        }
        switch try scopes.share(name, folder: server.folder) {
        case .login(let s):
            Out.line(s.usesToken
                ? "'\(s.name)' is now given to every account in its folder. Restart open chats there to give them it."
                : "'\(s.name)' now signs in once for every account. Next: spillover mcp login \(s.name)")
        case .everywhere(let n):
            Out.line("'\(n)' now loads in every folder. Restart open chats to give them it.")
        }
    }

    // MARK: delegate

    /// `raw` is everything after `delegate`, for the getopts-style run options (-d -m -w -x -T -t).
    /// `spillover delegate --help`.
    static let delegateHelp = """
        spillover delegate [--tier quick|standard|heavy] "<task>" [-d DIR] [-m MODEL] [-w] [-x] [-T TOOLS] [-t SECS]

        Runs a headless agent on the task and prints its answer. Where it runs:
          1. Your Claude accounts switched on for delegates (all off at first), the one under its cap
             with the most limit left, on the tier's Claude model (Quick: Haiku; Standard, Heavy: Sonnet).
             A read-only run that meets an account's limit goes on to the next one.
          2. Otherwise the tier's models on your providers, through the gateway.
        A paused delegate (spillover delegate pause) runs nothing. -m, or a run started from inside a
        delegated run, goes to the providers only.

          --tier T     quick, standard (the default) or heavy
          -d DIR       the folder the agent works in (default: here)
          -m MODEL     one provider model, by name, for this run
          -w           let it edit and write files (read-only otherwise)
          -x           let it run shell commands
          -T TOOLS     the tools it may use, comma-separated
          -t SECS      give up after this long (default 900)

        Your Claude accounts:
          spillover delegate accounts [--json]           each account, on or off, its cap and use
          spillover delegate accounts on|off <name>      use an account for delegated runs, or stop
          spillover delegate accounts cap <name> <pct>   stop using it past this much of its limit (default 70)

        Also: spillover delegate usage | pause | resume | providers | tier | image | video (spillover help)
        """

    func delegate(_ raw: [String], _ args: Args) throws {
        let delegates = Delegates(env: env)
        let admin = [
            "gateway", "providers", "provider", "key", "default", "tier", "tiers", "frequency", "pause", "resume", "usage", "import", "instructions",
            "media", "accounts",
        ]
        if let first = raw.first, let kind = Delegates.MediaKind(rawValue: first) {
            try generate(kind, Array(raw.dropFirst()), delegates)
            return
        }
        if let first = raw.first, admin.contains(first) {
            try delegateAdmin(first, args, delegates)
            return
        }
        let usage = "spillover delegate [--tier quick|standard|heavy] \"<task>\" [-d DIR] [-m MODEL] [-w] [-x] [-T TOOLS] [-t SECS]"
            + "\n(spillover delegate --help for more)"
        if raw.first == "-h" || raw.first == "--help" {
            Out.line(Self.delegateHelp)
            return
        }
        var request = Delegates.Request(task: "", directory: FileManager.default.currentDirectoryPath)
        var words: [String] = []
        var i = 0
        func value() throws -> String {
            i += 1
            guard i < raw.count else { throw CLIError.usage(usage) }
            return raw[i]
        }
        while i < raw.count {
            switch raw[i] {
            case "-d", "--dir": request.directory = try value()
            case "-m", "--model": request.model = try value()
            case "--tier":
                guard let t = Delegates.Tier(rawValue: try value()) else { throw CLIError.usage(usage) }
                request.tier = t
            case "-w", "--write": request.write = true
            case "-x", "--bash": request.bash = true
            case "-T", "--tools": request.tools = try value()
            case "-t", "--timeout":
                guard let secs = TimeInterval(try value()), secs > 0 else { throw CLIError.usage(usage) }
                request.timeout = secs
            case "--":
                words += raw[(i + 1)...]
                i = raw.count
            case let other where other.hasPrefix("-") && other.count > 1:
                throw CLIError.usage("Unknown option '\(other)'.\n\(usage)")
            case let word:
                words.append(word)
            }
            i += 1
        }
        request.task = words.joined(separator: " ")
        guard !request.task.trimmingCharacters(in: .whitespaces).isEmpty else { throw CLIError.usage(usage) }
        let result = try delegates.delegate(request)
        FileHandle.standardOutput.write(Data(result.stdout.utf8))
        if !result.stderr.isEmpty { Out.err(result.stderr.trimmingCharacters(in: .newlines)) }
        if result.timedOut { throw CLIError.failed("The agent did not finish within \(Int(request.timeout))s.") }
        if result.status != 0 { exit(result.status) }
    }

    private func delegateAdmin(_ sub: String, _ args: Args, _ d: Delegates) throws {
        let list = { (o: String) in
            (args.option(o) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        switch sub {
        case "gateway":
            try delegateGateway(args, d)
        case "providers":
            let config = d.config()
            if args.flag("json") {
                struct Listing: Encodable {
                    let providers: [Delegates.ProviderStatus]
                    let presets: [Delegates.Preset]
                    let defaultModel: String?
                    let nightModel: String?
                    let nightStart: String
                    let nightEnd: String
                    let currentModel: String?
                }
                try Out.json(
                    Listing(
                        providers: d.providers(), presets: Delegates.presets, defaultModel: config.defaultModel,
                        nightModel: config.nightModel, nightStart: config.nightStart, nightEnd: config.nightEnd,
                        currentModel: d.currentModel()))
                return
            }
            let providers = d.providers()
            if providers.isEmpty {
                Out.line("No providers yet. Add one:")
                Out.line("  spillover delegate provider add <name> openai|anthropic|comfyui <url> --models a,b")
                for p in Delegates.presets {
                    Out.line("  spillover delegate provider add <name> --preset \(p.id) --models a,b   (\(p.title))")
                }
                Out.line("Or take in an existing LiteLLM gateway folder: spillover delegate import <folder>")
                return
            }
            Out.table([["NAME", "KIND", "KEY", "ADDRESS", "MODELS"]]
                + providers.map {
                    $0.kind == .comfyui
                        ? [$0.name, $0.kind.rawValue, "-", $0.baseURL, $0.templates.isEmpty ? "(no templates)" : "templates: " + $0.templates.joined(separator: ", ")]
                        : [$0.name, $0.kind.rawValue, $0.hasKey ? "set" : "missing", $0.baseURL, $0.models.joined(separator: ", ")]
                })
            Out.line()
            printTiers(d)
        case "provider":
            let action = args.positional(2)
            guard let name = args.positional(3) else {
                throw CLIError.usage(
                    "spillover delegate provider add <name> <openai|anthropic|comfyui> <url> --models a,b\n"
                        + "spillover delegate provider add <name> --preset <id> --models a,b\n"
                        + "spillover delegate provider models <name> a,b\n"
                        + "spillover delegate provider remove <name>")
            }
            switch action {
            case "add":
                var kind: Delegates.Kind
                var url: String
                if let id = args.option("preset") {
                    guard let p = Delegates.presets.first(where: { $0.id == id }) else {
                        throw CLIError.usage("Presets: " + Delegates.presets.map(\.id).joined(separator: ", "))
                    }
                    (kind, url) = (p.kind, p.baseURL)
                } else {
                    guard let k = args.positional(4).flatMap(Delegates.Kind.init(rawValue:)), let u = args.positional(5) else {
                        throw CLIError.usage("spillover delegate provider add <name> <openai|anthropic|comfyui> <url> --models a,b")
                    }
                    (kind, url) = (k, u)
                }
                try d.addProvider(name: name, kind: kind, baseURL: url, models: list("models"))
                Out.line(kind == .comfyui
                    ? "Added '\(name)'. Next: spillover delegate media import-workflow <file> --name <name> --kind image|video --server \(name)"
                    : "Added '\(name)'. Next: spillover delegate key \(name)   (the key is read from standard input)")
            case "models":
                let models = args.positional(4).map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } } ?? list("models")
                try d.setModels(name, models.filter { !$0.isEmpty })
                Out.line("'\(name)' serves: " + (models.isEmpty ? "nothing" : models.joined(separator: ", ")))
            case "remove":
                try d.removeProvider(name)
                Out.line("Removed '\(name)' and its key.")
            default:
                throw CLIError.usage("spillover delegate provider add|models|remove <name> ...")
            }
            if d.gatewayStatus().running, d.config().providers.first(where: { $0.name == name })?.kind != .comfyui {
                Out.line("Restart the gateway to use it: spillover delegate gateway restart")
            }
        case "key":
            guard let provider = args.positional(2) else { throw CLIError.usage("spillover delegate key <provider>   (key on standard input)") }
            var key = ""
            if isatty(STDIN_FILENO) == 1 {
                // Typed by hand: not echoed.
                if let typed = getpass("Key for \(provider): ") { key = String(cString: typed) }
            } else {
                key = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            }
            key = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { throw CLIError.usage("No key given. Pipe it in: spillover delegate key \(provider) < file") }
            try d.setKey(provider, key: key)
            Out.line("Saved the key for '\(provider)' (owner-only file; never shown).")
            if d.gatewayStatus().running { Out.line("Restart the gateway to use it: spillover delegate gateway restart") }
        case "default":
            guard let model = args.positional(2) else {
                throw CLIError.usage("spillover delegate default <model> [--night <model>|none] [--window 17:00-03:00]")
            }
            let night = args.option("night")
            var start: String?, end: String?
            if let w = args.option("window") {
                let parts = w.split(separator: "-").map(String.init)
                guard parts.count == 2 else { throw CLIError.usage("--window takes a range like 17:00-03:00") }
                (start, end) = (parts[0], parts[1])
            }
            try d.setDefault(model, night: night == "none" ? nil : night, clearNight: night == "none", nightStart: start, nightEnd: end)
            let c = d.config()
            Out.line("Default model: \(c.defaultModel ?? model)" + (c.nightModel.map { "; \(c.nightStart)-\(c.nightEnd): \($0)" } ?? ""))
        case "tier", "tiers":
            guard sub == "tier", let raw = args.positional(2) else {
                printTiers(d)
                return
            }
            let tierUsage = "spillover delegate tier quick|standard|heavy [<model>[,<model>...]|standard] [--night <model>[,<model>...]|none] [--claude haiku|sonnet|opus|none]"
            guard let tier = Delegates.Tier(rawValue: raw) else { throw CLIError.usage(tierUsage) }
            let model = args.positional(3)
            let night = args.option("night")
            let claude = args.option("claude")
            guard model != nil || night != nil || claude != nil else { throw CLIError.usage(tierUsage) }
            var sub: Delegates.ClaudeModel?
            if let claude, claude != "none" {
                guard let c = Delegates.ClaudeModel(rawValue: claude) else { throw CLIError.usage(tierUsage) }
                sub = c
            }
            func list(_ raw: String?) -> [String]? {
                raw.map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            }
            let useStandard = model == "standard"
            try d.setTier(
                tier, models: useStandard ? nil : list(model), useStandard: useStandard,
                night: night == "none" ? nil : list(night), clearNight: night == "none",
                claude: sub, clearClaude: claude == "none")
            printTiers(d)
        case "frequency":
            guard let raw = args.positional(2) else {
                Out.line(d.config().howOften.rawValue)
                return
            }
            guard let f = Delegates.Frequency(rawValue: raw) else { throw CLIError.usage("spillover delegate frequency rarely|balanced|often") }
            try d.setFrequency(f)
            Out.line("Claude is told to delegate \(f == .rarely ? "rarely" : f == .often ? "often" : "when it fits")."
                + (d.instructionsOn ? " The block in ~/.claude/CLAUDE.md was updated." : ""))
        case "pause":
            Out.line(try d.pause() ? "Delegating is paused: delegated runs are refused until spillover delegate resume." : "Delegating was already paused.")
        case "resume":
            Out.line(try d.resume() ? "Delegating runs again." : "Delegating was not paused.")
        case "usage":
            let rows = d.usage(since: args.option("since"))
            if args.flag("json") {
                // Unchanged shape (the gateway's rows); runs per Claude account: delegate accounts --json.
                try Out.json(rows)
                return
            }
            let runs = Delegates.ClaudeAccounts(env: env).runs(since: args.option("since"))
            guard !rows.isEmpty || !runs.isEmpty else {
                Out.line("No delegated requests yet.")
                return
            }
            if !rows.isEmpty {
                Out.table([["DAY", "MODEL", "CALLS", "FAILED", "IN", "OUT"]]
                    + rows.map { [$0.day, $0.model, "\($0.requests)", "\($0.failures)", Out.tokens($0.inputTokens), Out.tokens($0.outputTokens)] })
                let calls = rows.reduce(0) { $0 + $1.requests }
                let tokens = rows.reduce(0) { $0 + $1.inputTokens + $1.outputTokens }
                Out.line("\n\(calls) calls, \(Out.tokens(tokens)) tokens served off the Claude subscription.")
            }
            if !runs.isEmpty {
                if !rows.isEmpty { Out.line() }
                Out.line("Runs on your Claude accounts:")
                Out.table([["DAY", "ACCOUNT", "RUNS", "FAILED"]] + runs.map { [$0.day, $0.name, "\($0.runs)", "\($0.failures)"] })
            }
        case "accounts":
            try delegateAccounts(args)
        case "import":
            guard let folder = args.positional(2) else {
                throw CLIError.usage("spillover delegate import <folder>  (a folder with litellm.yaml and .env)")
            }
            let r = try d.importExisting(from: URL(fileURLWithPath: absolute(folder), isDirectory: true))
            Out.line("Took in \(r.providers.count) provider(s) with \(r.models) model(s): " + r.providers.joined(separator: ", "))
            Out.line(r.keys.isEmpty ? "No keys were found to copy." : "Copied the keys for: " + r.keys.joined(separator: ", "))
            Out.line("The source folder was left as it was.")
        case "instructions":
            switch args.positional(2) {
            case "on":
                Out.line(try d.enableInstructions()
                    ? "Claude now knows it can delegate (block added to ~/.claude/CLAUDE.md; any earlier version is backed up in ~/.spillover/backups)."
                    : "Already on.")
            case "off":
                Out.line(try d.disableInstructions() ? "Removed the delegate block from ~/.claude/CLAUDE.md." : "Already off.")
            case "preview":
                Out.line(d.instructionsText())
            case nil, "status":
                Out.line(d.instructionsOn ? "on" : "off")
                if d.state().instructionsConflict {
                    Out.line("~/.claude/CLAUDE.md also has a delegation section of its own; one of the two should go.")
                }
            default:
                throw CLIError.usage("spillover delegate instructions on|off|preview")
            }
        case "media":
            try delegateMedia(args, d)
        default:
            throw CLIError.usage("spillover delegate image|video|gateway|providers|provider|key|tier|frequency|pause|resume|usage|import|instructions|media|accounts")
        }
    }

    /// `spillover delegate accounts [--json]`, `accounts on|off <name>`, `accounts cap <name> <pct>`.
    private func delegateAccounts(_ args: Args) throws {
        let accounts = Delegates.ClaudeAccounts(env: env)
        let usage = "spillover delegate accounts [--json]\nspillover delegate accounts on|off <name>\nspillover delegate accounts cap <name> <percent>"
        switch args.positional(2) {
        case nil, "list":
            let list = accounts.statuses()
            if args.flag("json") {
                struct Listing: Encodable {
                    let accounts: [Delegates.ClaudeAccounts.Status]
                    let runs: [Delegates.ClaudeAccounts.RunRow]
                    let paused: Bool
                }
                try Out.json(Listing(accounts: list, runs: accounts.runs(since: args.option("since")), paused: Delegates(env: env).isPaused))
                return
            }
            guard !list.isEmpty else {
                Out.line("No account is signed in to Claude yet.")
                return
            }
            let next = accounts.pick()
            Out.table([["ACCOUNT", "DELEGATES", "CAP", "USED", "NOW", "RUNS (7 DAYS)"]]
                + list.map { a in
                    [a.name, a.on ? "on" : "off", "\(Int(a.cap.rounded()))%", a.used.map { "\(Int($0.rounded()))%" } ?? "unknown",
                        a.id == next?.id ? "next in line" : a.available ? "available" : a.why, "\(a.runs7Days)" + (a.failures7Days > 0 ? " (\(a.failures7Days) failed)" : "")]
                })
            if let next {
                Out.line("\nThe next delegated run goes to \(Delegates.ClaudeAccounts.shown(next)).")
            } else {
                Out.line("\nNo switched-on account is under its cap: delegated runs go to the providers.")
            }
            if Delegates(env: env).isPaused { Out.line("Delegating is paused: no run goes anywhere until spillover delegate resume.") }
        case "on", "off":
            guard let name = args.positional(3) else { throw CLIError.usage(usage) }
            let p = try accounts.account(named: name)
            let on = args.positional(2) == "on"
            try accounts.set(p.id, on: on)
            Out.line(on
                ? "Delegated runs may now use \(Delegates.ClaudeAccounts.shown(p)) while it is under its cap (\(Int(accounts.setting(p.id).cap ?? Delegates.ClaudeAccounts.defaultCap))% of its limit)."
                : "Delegated runs no longer use \(Delegates.ClaudeAccounts.shown(p)).")
        case "cap":
            guard let name = args.positional(3), let raw = args.positional(4) else { throw CLIError.usage(usage) }
            let p = try accounts.account(named: name)
            guard let pct = Double(raw.replacingOccurrences(of: "%", with: "")) else { throw Delegates.ClaudeAccounts.AccountError.badCap(raw) }
            try accounts.setCap(p.id, percent: pct)
            Out.line("Delegated runs stop using \(Delegates.ClaudeAccounts.shown(p)) at \(Int(pct.rounded()))% of its limit used.")
        default:
            throw CLIError.usage(usage)
        }
    }

    /// `spillover delegate image|video "<prompt>" ...`: prints the saved files' paths, one per line.
    private func generate(_ kind: Delegates.MediaKind, _ raw: [String], _ d: Delegates) throws {
        let usage = kind == .image
            ? "spillover delegate image \"<prompt>\" [-o PATH|DIR] [--size WxH] [-n N] [--image IN] [--model REF] [-t SECS] [--json]"
            : "spillover delegate video \"<prompt>\" [-o PATH|DIR] [--image START] [--seconds N] [--model REF] [-t SECS] [--json]"
        var request = Delegates.MediaRequest(kind: kind, prompt: "", directory: FileManager.default.currentDirectoryPath)
        var words: [String] = []
        var json = false
        var i = 0
        func value() throws -> String {
            i += 1
            guard i < raw.count else { throw CLIError.usage(usage) }
            return raw[i]
        }
        while i < raw.count {
            switch raw[i] {
            case "-o", "--output": request.output = try value()
            case "-m", "--model": request.model = try value()
            case "--image", "-i": request.image = try value()
            case "--json": json = true
            case "--size" where kind == .image, "-s" where kind == .image:
                let parts = try value().lowercased().split(separator: "x").compactMap { Int($0) }
                guard parts.count == 2, parts.allSatisfy({ (64...4096).contains($0) }) else {
                    throw CLIError.usage("--size takes a size like 1024x1024.")
                }
                (request.width, request.height) = (parts[0], parts[1])
            case "-n" where kind == .image:
                guard let n = Int(try value()), (1...8).contains(n) else { throw CLIError.usage("-n takes 1 to 8.") }
                request.count = n
            case "--seconds" where kind == .video:
                guard let s = Double(try value()), s > 0, s <= 60 else { throw CLIError.usage("--seconds takes 1 to 60.") }
                request.seconds = s
            case "-t", "--timeout":
                guard let secs = TimeInterval(try value()), secs > 0 else { throw CLIError.usage(usage) }
                request.timeout = secs
            case "--":
                words += raw[(i + 1)...]
                i = raw.count
            case let other where other.hasPrefix("-") && other.count > 1:
                throw CLIError.usage("Unknown option '\(other)'.\n\(usage)")
            case let word:
                words.append(word)
            }
            i += 1
        }
        request.prompt = words.joined(separator: " ")
        guard !request.prompt.trimmingCharacters(in: .whitespaces).isEmpty else { throw CLIError.usage(usage) }
        if !json {
            let first = request.model ?? d.mediaCandidates(kind, withImage: request.image != nil).first ?? "nothing"
            Out.err("\(request.image != nil && kind == .image ? "Editing the image" : kind == .image ? "Making the image" : "Making the video") with \(first)…")
        }
        let result = try d.generate(request)
        if json {
            try Out.json(result)
            return
        }
        for s in result.skipped { Out.err("Skipped \(s.model): \(s.error)") }
        for p in result.paths { Out.line(p) }
        Out.err("Made with \(result.model) in \(Int(result.seconds.rounded()))s.")
    }

    private func delegateMedia(_ args: Args, _ d: Delegates) throws {
        let usage = """
            spillover delegate media [--json]
            spillover delegate media image|video set <provider/model>[,...]
            spillover delegate media available [--json]
            spillover delegate media check [--json]
            spillover delegate media models [--server <name>] [--json]
            spillover delegate media allow|disallow <server> <model file>[,...]
            spillover delegate media import-workflow <file> --name <name> --kind image|video [--server <name|url>]
            spillover delegate media import-workflow --from-server <name> --template <library name> [--name <name>] [--kind image|video] [--model <file>] [--fast]
            spillover delegate media remove-workflow <name>
            """
        switch args.positional(2) {
        case nil, "list":
            let s = d.state().media
            if args.flag("json") {
                try Out.json(s)
                return
            }
            printMedia(d)
        case "image", "video":
            let kind = Delegates.MediaKind(rawValue: args.positional(2)!)!
            guard args.positional(3) == "set" else {
                Out.line(d.config().mediaList(kind).joined(separator: "\n"))
                return
            }
            let refs = (args.positional(4) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            try d.setMedia(kind, refs)
            printMedia(d)
        case "available":
            let offers = d.availableMedia()
            if args.flag("json") {
                try Out.json(offers)
                return
            }
            guard !offers.isEmpty else {
                Out.line("Nothing offered yet: add a Model Studio provider, or a ComfyUI server with a workflow template.")
                return
            }
            Out.table([["KIND", "MODEL"]] + offers.map { [$0.kind.rawValue, $0.ref] })
        case "check":
            let found = d.checkMedia()
            if args.flag("json") {
                struct Checked: Encodable {
                    let model: String
                    let ok: Bool
                    let checkedAt: Double
                }
                try Out.json(found.keys.sorted().map { Checked(model: $0, ok: found[$0]!.ok, checkedAt: found[$0]!.checkedAt) })
                return
            }
            guard !found.isEmpty else {
                Out.line("No image or video models to check.")
                return
            }
            Out.table([["MODEL", "RESULT"]] + found.keys.sorted().map { [$0, found[$0]!.ok ? "ok" : "not available"] })
        case "models":
            let rows = d.refreshComfyModels(args.option("server"))
            if args.flag("json") {
                try Out.json(rows)
                return
            }
            guard !rows.isEmpty else {
                Out.line("No ComfyUI server answered with its models.")
                return
            }
            Out.table([["MODEL", "SERVER", "ALLOWED", "STATUS", "WORKFLOW"]] + rows.map { m in
                let status: String
                switch m.status {
                case .usable: status = "usable (\(m.kind?.rawValue ?? "?"))"
                case .importable: status = "can import (\(m.kind?.rawValue ?? "?"))"
                case .unused: status = "not used by delegates (\(m.family ?? "other"))"
                case .none: status = "no workflow yet"
                }
                let workflow = m.status == .usable ? m.templates.joined(separator: ", ") : m.official.prefix(3).joined(separator: ", ")
                return [m.file, m.provider, m.allowed ? "yes" : "no", status, workflow.isEmpty ? "-" : workflow]
            })
            if rows.contains(where: { !$0.allowed }) {
                Out.line("\nModels not allowed are on the server but never run. Allow one: spillover delegate media allow <server> <file>")
            }
            if rows.contains(where: { $0.status == .importable }) {
                Out.line("\nImport one: spillover delegate media import-workflow --from-server <server> --template <workflow>")
            }
        case "allow", "disallow":
            guard let server = args.positional(3), let raw = args.positional(4) else { throw CLIError.usage(usage) }
            let files = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if args.positional(2) == "allow" { try d.setAllowed(server, allow: files) } else { try d.setAllowed(server, disallow: files) }
            let p = d.config().providers.first { $0.name == server }
            let now = p.map { d.allowedFiles($0).sorted() } ?? []
            Out.line("\(server) lets delegates run: " + (now.isEmpty ? "nothing" : now.joined(separator: ", ")))
        case "import-workflow" where args.option("from-server") != nil:
            guard let official = args.option("template") else { throw CLIError.usage(usage) }
            var kind: Delegates.MediaKind?
            if let k = args.option("kind") {
                guard let parsed = Delegates.MediaKind(rawValue: k) else { throw CLIError.usage(usage) }
                kind = parsed
            }
            let r = try d.importOfficialWorkflow(
                server: args.option("from-server"), template: official, name: args.option("name"), kind: kind,
                model: args.option("model"), fast: args.flag("fast"))
            if args.flag("json") {
                try Out.json(r)
                return
            }
            for n in r.notes { Out.err(n) }
            Out.line("Saved the template '\(r.template.name)' (\(r.template.kind.rawValue) with \(r.model), on \(r.template.provider)). Use it as \(r.template.ref).")
            Out.line("Placeholders: " + (r.template.placeholders.isEmpty ? "none" : r.template.placeholders.joined(separator: ", ")))
        case "import-workflow":
            guard let file = args.positional(3), let name = args.option("name"),
                let kind = args.option("kind").flatMap(Delegates.MediaKind.init(rawValue:))
            else { throw CLIError.usage(usage) }
            let info = try d.importWorkflow(
                from: URL(fileURLWithPath: absolute(file)), name: name, kind: kind, server: args.option("server"))
            Out.line("Saved the template '\(info.name)' (\(info.kind.rawValue), on \(info.provider)). Use it as \(info.ref).")
            if !info.placeholders.contains("prompt") {
                Out.err("It has no {{prompt}} placeholder, so every run makes the same thing. Put {{prompt}} where the text goes.")
            }
            Out.line("Placeholders: " + (info.placeholders.isEmpty ? "none" : info.placeholders.joined(separator: ", ")))
        case "remove-workflow":
            guard let name = args.positional(3) else { throw CLIError.usage(usage) }
            try d.removeWorkflow(name)
            Out.line("Removed the template '\(name)'.")
        default:
            throw CLIError.usage(usage)
        }
    }

    private func printMedia(_ d: Delegates) {
        let s = d.state().media
        let health = Dictionary(uniqueKeysWithValues: s.health.map { ($0.model, $0.ok) })
        func names(_ list: [String]) -> String {
            list.isEmpty ? "none" : list.map { ref in
                let notes = [health[ref] == false ? "failing" : nil, s.imageInput[ref] == .needs ? "needs --image" : s.imageInput[ref] == .takes ? "takes --image" : nil]
                    .compactMap { $0 }
                return notes.isEmpty ? ref : "\(ref) (\(notes.joined(separator: ", ")))"
            }.joined(separator: ", ")
        }
        Out.table([["KIND", "MODELS, IN ORDER", "NOW"], ["image", names(s.image), s.currentImage ?? "-"], ["video", names(s.video), s.currentVideo ?? "-"]])
        if !s.templates.isEmpty {
            Out.line()
            Out.table([["TEMPLATE", "KIND", "SERVER", "PLACEHOLDERS"]]
                + s.templates.map { [$0.ref, $0.kind.rawValue, $0.provider, $0.placeholders.joined(separator: ", ")] })
        }
    }

    private func printTiers(_ d: Delegates) {
        let c = d.config()
        let health = d.loadHealth()
        func names(_ list: [String]) -> String {
            list.map { health[$0]?.ok == false ? "\($0) (failing)" : $0 }.joined(separator: ", ")
        }
        Out.table([["TIER", "MODELS", "AT NIGHT", "NOW", "OR CLAUDE"]]
            + Delegates.Tier.allCases.map { t in
                let r = c.route(t)
                return [
                    t.rawValue, r.models.isEmpty ? "(standard's)" : names(r.models),
                    r.nightModels.isEmpty ? "-" : names(r.nightModels), d.model(for: t) ?? "none",
                    r.claude?.rawValue ?? "-",
                ]
            })
        Out.line("Night: \(c.nightStart)-\(c.nightEnd). How often Claude delegates: \(c.howOften.rawValue).")
    }

    private func delegateGateway(_ args: Args, _ d: Delegates) throws {
        let port = Delegates.port
        func start() throws {
            if !d.isInstalled {
                Out.line("Installing LiteLLM \(d.config().litellmVersion) into ~/.spillover/delegate/venv (once; a few minutes)...")
                try d.installGateway()
            }
            Out.line(try d.startGateway() == nil ? "Gateway already up on 127.0.0.1:\(port)." : "Gateway up on 127.0.0.1:\(port).")
        }
        switch args.positional(2) ?? "status" {
        case "install":
            let up = try d.setUpGateway()
            Out.line("LiteLLM \(d.config().litellmVersion) is installed.")
            if up {
                printGatewayStatus(d.gatewayStatus())
            } else {
                Out.line("Its service is set up with the first start, once a provider has a key: spillover delegate key <provider>")
            }
        case "refresh":
            // Run by the desktop app when it starts: after an update the service runs this version.
            Out.line(try d.refreshGatewayService() ? "Updated and restarted the gateway's service." : "Nothing to update.")
        case "uninstall":
            Out.line(try d.uninstallGatewayService()
                ? "Stopped the gateway and removed its service. LiteLLM, keys and settings were kept; the next start sets the service up again."
                : "No gateway service is installed.")
        case "start":
            try start()
        case "stop":
            let stopped = d.stopGateway()
            Out.line(stopped ? "Stopped." : "Not running.")
            if let note = d.portNote() { Out.line(note) }
        case "restart":
            if d.isInstalled {
                try d.restartGateway()
                Out.line("Gateway restarted on 127.0.0.1:\(port).")
            } else {
                try start()
            }
        case "status":
            let s = d.gatewayStatus()
            if args.flag("json") {
                try Out.json(s)
                return
            }
            printGatewayStatus(s)
        case "check" where args.positional(3) == nil:
            guard d.gatewayStatus().answering else { throw CLIError.failed(d.portNote() ?? "Gateway DOWN on :\(port).") }
            let found = d.checkModels()
            if args.flag("json") {
                try Out.json(found)
                return
            }
            Out.table([["MODEL", "RESULT"]] + found.keys.sorted().map { m in
                let h = found[m]!
                if let why = h.notServed { return [m, "SKIPPED (\(why))"] }
                return [m, h.ok ? "OK" : (h.answeredBy.map { "FAIL (the gateway answered with \($0))" } ?? "FAIL")]
            })
            if found.values.contains(where: { !$0.ok }) {
                Out.line("Runs skip failing models while a working one is listed.")
            }
        case "check":
            let (model, ok) = d.checkGateway(model: args.positional(3))
            guard d.gatewayStatus().answering else { throw CLIError.failed(d.portNote() ?? "Gateway DOWN on :\(port).") }
            if ok {
                Out.line("OK   gateway and provider reachable (\(model))")
            } else {
                if let why = d.loadHealth()[model]?.notServed { throw CLIError.failed("SKIPPED \(model): \(why)") }
                if let other = d.loadHealth()[model]?.answeredBy {
                    throw CLIError.failed("FAIL \(model) is not answering; the gateway answered with \(other) instead")
                }
                throw CLIError.failed("FAIL gateway up but the round trip failed (\(model)); see: spillover delegate gateway logs")
            }
        case "logs":
            Out.line(d.logTail(Int(args.positional(3) ?? "") ?? 40))
        default:
            throw CLIError.usage("spillover delegate gateway start|stop|restart|status|check [model]|logs [N]|install|uninstall")
        }
    }

    private func printGatewayStatus(_ s: Delegates.GatewayStatus) {
        let up = s.startedAt.map { ", up " + Delegates.span(Date().timeIntervalSince1970 - $0) } ?? ""
        let process = s.pid.map { "  pid \($0)\(up)" } ?? ""
        if s.answering {
            Out.line("UP   :\(s.port)\(process)")
        } else if s.installed {
            Out.line("DOWN :\(s.port)\(process)")
        } else {
            Out.line("DOWN :\(s.port) (not installed: spillover delegate gateway install)")
        }
        Out.line("Service: " + (s.service.map { "\($0), restarts it whenever it ends" } ?? s.serviceNote ?? "none"))
        if s.service != nil, let note = s.serviceNote { Out.line(note) }
        if let r = s.lastRestart {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH:mm:ss"
            Out.line("Last restart: \(f.string(from: Date(timeIntervalSince1970: r.at))), \(r.reason)")
        }
    }

    // MARK: profile

    func profile(_ args: Args) throws {
        let sub = args.positional(1) ?? "list"
        switch sub {
        case "list":
            let profiles = try service.allProfiles()
            Out.table(
                [["ID", "NAME", "DIRECTORY"]]
                    + profiles.map { [$0.id, $0.displayName, $0.configDir ?? "~/.claude (Claude's default)"] })
        case "logins":
            try logins(args)
        case "sharing":
            try sharing(args)
        case "login-ok":
            // The user says an account's new Claude login is right: stop warning about it.
            let p = try requireProfile(args.positional(2))
            if try LoginWatch(env: env).dismiss(p.id) {
                Out.line("Noted: '\(p.id)' keeps its new login.")
            } else {
                Out.line("No login change waiting for '\(p.id)'.")
            }
        case "create":
            guard let name = args.positional(2) else { throw CLIError.usage("spillover profile create <name>") }
            let p = try service.profiles.create(displayName: name)
            if args.flag("json") {
                struct Created: Encodable { let id: String; let name: String; let configDir: String? }
                try Out.json(Created(id: p.id, name: p.displayName, configDir: p.configDir))
                return
            }
            Out.line("Created profile '\(p.id)' at \(p.configDir ?? "")")
            Out.line("Next: spillover profile login \(p.id)")
        case "adopt":
            guard let name = args.positional(2), let dir = args.positional(3) else {
                throw CLIError.usage("spillover profile adopt <name> <existing-config-dir>")
            }
            let p = try service.profiles.adopt(displayName: name, directory: dir)
            Out.line("Adopted \(dir) as profile '\(p.id)' (existing login kept).")
        case "login":
            let p = try requireProfile(args.positional(2))
            if args.flag("terminal") {
                try service.openLoginTerminal(for: p)
                Out.line("Opened Terminal to log in to '\(p.id)'.")
            } else {
                Out.line("Logging in to '\(p.id)'. Your browser will open; use the account you want for this profile.")
                let code = ClaudeCLI(env: env).loginInteractively(profile: p)
                if code != 0 { throw CLIError.failed("login exited with \(code)") }
            }
        case "logout":
            let p = try requireProfile(args.positional(2))
            let code = ClaudeCLI(env: env).logoutInteractively(profile: p)
            if code != 0 { throw CLIError.failed("logout exited with \(code)") }
        case "rename":
            guard let id = args.positional(2), let name = args.positional(3) else {
                throw CLIError.usage("spillover profile rename <id> <new name>")
            }
            try service.profiles.rename(id: id, to: name)
            Out.line("Renamed '\(id)'.")
        case "remove":
            guard let id = args.positional(2) else {
                throw CLIError.usage("spillover profile remove <id> [--unassign] [--delete-dir]")
            }
            try service.removeProfile(
                id: id, unassign: args.flag("unassign"), deleteDirectory: args.flag("delete-dir"))
            Out.line("Removed profile '\(id)'. Its Keychain login (if any) is untouched; log out first if you want it gone.")
        case "share", "unshare":
            let p = try requireProfile(args.positional(2))
            let items = Array(args.positionals.dropFirst(3))
            guard !items.isEmpty else {
                throw CLIError.usage(
                    "spillover profile \(sub) <id> <item...> [--from <id>] [--replace]\nItems: \(ProfileSharing.shareable.joined(separator: ", "))"
                )
            }
            let sharing = ProfileSharing(env: env)
            let source = try requireProfile(args.option("from") ?? Profile.defaultID)
            for item in items {
                if sub == "share" {
                    try sharing.share(item, from: source, to: p, replace: args.flag("replace"))
                    Out.line("\(item): linked from '\(source.id)'")
                } else {
                    try sharing.unshare(item, in: p)
                    Out.line("\(item): unlinked")
                }
            }
        default:
            throw CLIError.usage("Unknown profile command '\(sub)'. See `spillover help`.")
        }
    }

    private func requireProfile(_ id: String?) throws -> Profile {
        guard let id else { throw CLIError.usage("Missing profile id. See `spillover profile list`.") }
        guard let p = try service.profiles.profile(id: id) else { throw ProfileError.notFound(id) }
        return p
    }

    // MARK: route

    /// Every assignment, with the accounts a folder's Auto is limited to and what to know about them.
    private func printRoutes(indent: String = "") throws {
        let rows = try FrontEndCommands(service: service).routeList()
        Out.table(rows.map { r in
            [indent + r.folder, "→ " + r.profileId + (r.autoAccounts.map { " (only \($0.accounts.map(\.id).joined(separator: ", ")))" } ?? "")]
        })
        for limited in rows.compactMap(\.autoAccounts) {
            for note in limited.notes { Out.line("\(indent)\(limited.folder): \(note)") }
        }
        for note in try FrontEndCommands(service: service).waitingChoices() { Out.line(indent + note) }
    }

    func route(_ args: Args) throws {
        let sub = args.positional(1) ?? "list"
        switch sub {
        case "list":
            if args.flag("json") { return try routeListJSON() }
            if try service.routes.routes().isEmpty { Out.line("No folders assigned. Every folder uses the Default account.") }
            try printRoutes()
        case "set", "assign":
            let commands = FrontEndCommands(service: service)
            let asked = try commands.routeSet(Array(args.raw.dropFirst(2)))
            let folder = absolute(asked.folder), id = asked.account
            let before = try service.routes.route(on: folder), choice = try service.routes.choice(on: folder)
            let start = try service.routes.autoChoice(for: folder)
            let route = try service.assign(folder: folder, to: id, accounts: asked.accounts)
            defer { if let copies = start?.copiesNote, route.accounts.map(Set.init) != choice.map(Set.init) { Out.line(copies) } }
            defer { if let back = try? commands.wayBack(on: folder, route: before, choice: choice) { Out.line(back) } }
            Out.line("\(route.folder) → \(id)")
            if let limited = Resolver(env: env).autoAccounts(cwd: route.folder) {
                Out.line("Auto uses only \(limited.accounts.map(\.name).joined(separator: ", ")) here.")
                if asked.accounts == .keep, let start { Out.line(FrontEndCommands.taken(start, on: folder)) }
                if let note = limited.openChatsNote(movesOpenChats: AutoPolicyStore(env: env).current().moveOpenChats) { Out.line(note) }
                for note in limited.notes { Out.line(note) }
                return
            }
            Out.line("New Claude sessions in this folder (and below) use '\(id)'. Running sessions keep their account until restarted.")
        case "unset", "unassign":
            guard let given = args.positional(2), args.raw.count == 3 else { throw CLIError.usage("spillover route unset <folder>") }
            let folder = absolute(given)
            let before = try service.routes.route(on: folder), choice = try service.routes.choice(on: folder)
            try service.unassign(folder: folder)
            Out.line("Unassigned. The folder now uses the Default account (or a parent folder's route).")
            if let back = try FrontEndCommands(service: service).wayBack(on: folder, route: before, choice: choice) { Out.line(back) }
        case "which":
            let folder = absolute(args.positional(2) ?? FileManager.default.currentDirectoryPath)
            if args.flag("json") { return try whichJSON(folder: folder) }
            let explained = Resolver(env: env).explain(cwd: folder)
            defer { for note in (try? FrontEndCommands(service: service).waitingChoices(on: folder)) ?? [] { Out.line("  \(note)") } }
            switch explained.resolution {
            case .unrouted:
                Out.line("\(folder): no route — Claude runs with your normal (Default) account.")
            case .routed(let p, let r):
                if explained.viaMainRepository {
                    Out.line("\(folder): \(p.displayName) [\(p.id)] via its main repository (\(r.folder))")
                } else {
                    Out.line("\(folder): \(p.displayName) [\(p.id)] via \(r.folder)")
                }
            case .refused(let refusal):
                Out.line("\(folder): Claude would REFUSE to start — \(refusal.message)")
                return
            }
            if let limited = Resolver(env: env).autoAccounts(cwd: folder) {
                Out.line("  Auto, only \(limited.accounts.map(\.name).joined(separator: ", "))")
                for note in limited.notes { Out.line("  \(note)") }
            }
        default:
            throw CLIError.usage("Unknown route command '\(sub)'. See `spillover help`.")
        }
    }

    func absolute(_ path: String) -> String {
        if path.hasPrefix("/") || path.hasPrefix("~") { return path }
        return (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(path)
    }

    // MARK: install / uninstall

    func install(_ args: Args) throws {
        let setup = Setup(env: env)
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw CLIError.failed("cannot locate my own executable")
        }
        var steps = setup.installBinaries(from: exe.deletingLastPathComponent()) + setup.refreshGateway() + setup.updateOpsBot()

        let wantsAll = args.flag("all")
        #if os(Linux)
        let timerOnly = args.flag("usage-timer")
        #else
        let timerOnly = false
        #endif
        var editors: [Editor] = []
        if let name = args.option("editor") {
            guard let e = Editor(rawValue: name) else {
                throw CLIError.usage("Unknown editor '\(name)'. One of: \(Editor.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            editors = [e]
        } else if wantsAll || !args.flag("shell") && !args.flag("statusline") && !timerOnly {
            editors = Editor.installed(env: env).filter { $0 == .code || wantsAll }
        }
        for editor in editors { steps.append(setup.connectEditor(editor, force: args.flag("force"))) }
        if args.flag("shell") || wantsAll { steps += setup.connectShell() }
        #if os(Linux)
        // The background refresher is a fallback that does nothing while an app refreshes, so a
        // plain install sets it up too; a timer from an earlier version is brought up to date.
        let plain = args.option("editor") == nil && !args.flag("shell") && !args.flag("statusline")
        if args.flag("usage-timer") || wantsAll || plain {
            steps += setup.connectUsageTimer()
        } else {
            steps += setup.refreshUsageTimer()
        }
        #endif
        if args.flag("statusline") || wantsAll {
            var profiles = try service.allProfiles()
            if let only = args.option("profile") {
                profiles = profiles.filter { $0.id == only }
                if profiles.isEmpty { throw ProfileError.notFound(only) }
            }
            for p in profiles { steps.append(setup.connectStatusline(for: p)) }
        }
        report(steps)
        Out.line()
        Out.line("Restart Claude sessions (or reload VS Code windows) for routing to take effect.")
    }

    func uninstall(_ args: Args) throws {
        let setup = Setup(env: env)
        var steps: [Setup.Step] = []
        if let name = args.option("editor") {
            guard let e = Editor(rawValue: name) else {
                throw CLIError.usage("Unknown editor '\(name)'. One of: \(Editor.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            steps.append(setup.disconnectEditor(e))
        }
        if args.flag("shell") { steps += setup.disconnectShell() }
        if args.flag("statusline") {
            var profiles = try service.allProfiles()
            if let only = args.option("profile") { profiles = profiles.filter { $0.id == only } }
            for p in profiles { steps.append(setup.disconnectStatusline(for: p)) }
        }
        #if os(Linux)
        if args.flag("usage-timer") { steps += setup.disconnectUsageTimer() }
        #endif
        if !steps.isEmpty {
            report(steps)
            if steps.contains(where: { !$0.ok }) { exit(1) }
            return
        }
        report(setup.uninstallAll())
        Out.line("Profiles, logins and folder assignments were kept. Delete ~/.spillover to remove them too.")
    }

    #if os(Linux)
    /// `spillover login-start [on|off|default] --app <path>`: the desktop app starts at login.
    /// `default` is the packaged app's first run (on, unless a choice is on record).
    func loginStart(_ args: Args) throws {
        let setup = Setup(env: env)
        let action = args.positionals.dropFirst().first
        let app = args.option("app") ?? LoginStart.packagedApp
        let steps: [Setup.Step]
        switch action {
        case nil:
            Out.line(LoginStart(env: env).isOn ? "on" : "off")
            return
        case "on": steps = setup.connectLoginStart(app: app)
        case "off": steps = setup.disconnectLoginStart()
        case "default": steps = setup.connectLoginStart(app: app, ifUnset: true)
        default: throw CLIError.usage("spillover login-start [on|off|default] [--app <path>]")
        }
        report(steps)
        if steps.contains(where: { !$0.ok }) { exit(1) }
    }
    #endif

    private func report(_ steps: [Setup.Step]) {
        for s in steps { Out.line("\(s.ok ? "✓" : "✗") \(s.name): \(s.detail)") }
    }

    // MARK: usage

    /// `--by app|mac-app|background|command` (default command): who is refreshing.
    static func refreshSource(_ args: Args) throws -> LimitsRefresh.Source {
        guard let by = args.option("by") else { return .command }
        guard let source = LimitsRefresh.Source(rawValue: by) else {
            throw CLIError.usage("Unknown --by '\(by)'. One of: \(LimitsRefresh.Source.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return source
    }

    func usage(_ args: Args) throws {
        if args.flag("refresh") {
            // `--if-due` is the background refresher (the usage timer): it skips when anyone
            // refreshed within the cadence. One line, counts only: it goes to the journal.
            let result = service.refreshUsage(by: try Self.refreshSource(args), ifDue: args.flag("if-due"))
            Out.line(LimitsRefresh.logLine(result, now: Date()))
            return
        }
        let days = Int(args.option("days") ?? "7") ?? 7
        let since = Date().addingTimeInterval(-Double(days) * 86400)
        let prices = PriceTable.load(env: env)
        let snapshots = service.usageSnapshots()
        for p in try service.allProfiles() {
            Out.line("\(p.displayName) [\(p.id)]")
            if let s = snapshots[p.id], !s.windows.isEmpty {
                for w in s.windows {
                    Out.line("  \(w.kind.label): \(Out.percent(w.effectivePercentage())) used, resets \(Out.relative(w.resetsAt))")
                }
                Out.line("  (captured \(Out.relative(s.capturedAt)))")
            } else {
                Out.line("  limits: not captured yet (run `spillover install --statusline`, then use Claude)")
            }
            let report = LocalUsageScanner(env: env).scan(profile: p, since: since, prices: prices)
            var line = "  last \(days)d: \(Out.tokens(report.total.total)) tokens in \(report.total.messages) replies"
            if !prices.models.isEmpty {
                line += String(format: ", ~$%.2f", report.pricedCostUSD)
                if !report.unpricedModels.isEmpty { line += " (+ unpriced models)" }
            }
            Out.line(line)
            let top = report.byProject.sorted { $0.value.total > $1.value.total }.prefix(3)
            for (project, totals) in top { Out.line("    \(Out.tokens(totals.total))  \(project)") }
        }
        let names = Dictionary(try service.allProfiles().map { ($0.id, $0.displayName) }, uniquingKeysWith: { a, _ in a })
        Out.line()
        if let last = LimitsRefresh(env: env).last() {
            Out.line("Limits last refreshed \(LimitsRefresh.summary(last, names: names, now: Date())).")
        } else {
            Out.line("Limits have not been refreshed on this computer yet (spillover usage --refresh).")
        }
        let ranked = HeadroomAdvisor.rank(profiles: try service.allProfiles(), snapshots: snapshots)
        if let best = ranked.first, best.peakPercentage != nil {
            Out.line()
            Out.line("Most headroom right now: \(best.profile.displayName)")
        }
    }

    // MARK: sessions

    func sessions(_ args: Args) {
        let scanner = SessionScanner(env: env)
        let assessed = scanner.assess(scanner.scan())
        if assessed.isEmpty {
            Out.line("No Claude sessions running.")
            return
        }
        var rows: [[String]] = [["PID", "ACCOUNT", "STATE", "FOLDER"]]
        for a in assessed {
            let state: String
            switch a.state {
            case .matches: state = "ok"
            case .stale(let expected): state = "restart → \(expected)"
            case .refusedNow: state = "folder refused now"
            case .unknownAccount: state = "unknown account"
            case .background: state = "background helper"
            }
            rows.append([
                "\(a.session.pid)", a.actualProfileId ?? "?", state, a.session.cwd ?? "?",
            ])
        }
        Out.table(rows)
    }

    /// Brings the editor's copy of recent VS Code chats up to date (what a reloaded panel shows).
    func syncHistory() {
        let profiles = (try? ProfileStore(env: env).all()) ?? [Profile.builtInDefault()]
        let scanner = SessionScanner(env: env)
        let onDefault = Set(
            scanner.assess(scanner.scan()).filter { $0.actualProfileId == Profile.defaultID }.compactMap(\.session.conversationId))
        let synced = EditorHistory(env: env).sync(profiles: profiles, skipping: onDefault, within: 8 * 86400)
        Out.line(synced.isEmpty ? "Every VS Code chat's history is already up to date." : "Brought \(synced.count) chat\(synced.count == 1 ? "" : "s") up to date. Reload a VS Code window to see them.")
        for id in synced { Out.line("  \(id)") }
    }

    /// Chats stopped by a usage limit, and what Spillover knows about resuming each (read-only).
    func stopped() {
        let profiles = (try? ProfileStore(env: env).all()) ?? [Profile.builtInDefault()]
        let stops = LimitStops(env: env).scan(profiles: profiles)
        if stops.isEmpty {
            Out.line("No chats stopped by a usage limit.")
            return
        }
        let resolver = Resolver(env: env)
        let usage = UsageStore(env: env)
        let history = UsageHistory(env: env)
        let time = DateFormatter()
        time.dateFormat = "EEE HH:mm"
        var rows: [[String]] = [["STOPPED", "ON", "CHAT", "STATE", "FOLDER"]]
        for stop in stops {
            var target: String?
            switch resolver.resolve(cwd: stop.cwd, preferring: stop.profileId, record: false) {
            case .routed(let p, _): target = p.id
            case .unrouted: target = Profile.defaultID
            case .refused: target = nil
            }
            let room = target.flatMap {
                LimitStops.roomSince(usage.load(profileId: $0), history: history.load(profileId: $0), after: stop.stoppedAt)
            }
            let entry = LimitResumeLog(env: env).entries()[stop.conversationId]
            var state = "waiting for room on \(target ?? "no account")"
            if let outcome = entry?.outcome {
                state = outcome
            } else if let room {
                let probe = LimitResumeLog.Entry(stoppedAt: stop.stoppedAt, roomSince: min(entry?.roomSince ?? room, room))
                state = LimitResumeLog.isMissed(probe) ? "missed (room since \(time.string(from: room)))"
                    : "resumes \(time.string(from: room.addingTimeInterval(LimitStops.grace))) on \(target!)"
            }
            rows.append([
                time.string(from: stop.stoppedAt), stop.profileId, stop.title ?? "?", state, stop.cwd,
            ])
        }
        Out.table(rows)
    }

    // MARK: statusline (called by Claude Code)

    func statusline() {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        let line = StatuslineCapture(env: env).handle(input: input, processEnv: env.processEnv)
        print(line)
    }

    // MARK: doctor / log / import / open

    func doctor(_ args: Args) {
        for check in service.doctor(includeKeychain: !args.flag("no-keychain")) {
            let mark: String
            switch check.status {
            case .ok: mark = "✓"
            case .warning: mark = "!"
            case .failure: mark = "✗"
            case .info: mark = "·"
            }
            Out.line("\(mark) \(check.title): \(check.detail)")
        }
    }

    func log(_ args: Args) {
        let n = Int(args.positional(1) ?? "20") ?? 20
        let lines = LaunchLog(env: env).tail(n)
        if lines.isEmpty { Out.line("No launches recorded yet.") }
        lines.forEach { Out.line($0) }
    }

    func open(_ args: Args) throws {
        guard let folder = args.positional(1) else { throw CLIError.usage("spillover open <folder> [--editor code]") }
        let editor = Editor(rawValue: args.option("editor") ?? "code") ?? .code
        let path = absolute(folder)
        if case .unrouted = service.resolve(folder: path) {
            Out.line("Note: \(path) has no route; Claude there uses your Default account.")
        }
        try service.open(folder: path, in: editor)
    }
}
