import Foundation

extension Delegates {
    /// The owner's own signed-in Claude accounts (Spillover profiles) as delegate targets.
    ///
    /// Opt-in per account: every account is off until switched on (`spillover delegate accounts on
    /// <name>`), and only switched-on accounts are ever used. Each has a cap (default 70% of its
    /// limit used). A run goes to the switched-on account under its cap with the most limit left;
    /// when there is none, delegating goes to the gateway's providers exactly as before.
    ///
    /// Sign-ins stay in each account's own folder: this keeps only the switches and caps
    /// (`delegate/claude-accounts.json`, owner-only) and one row per run (`delegate/claude-runs.jsonl`:
    /// time, account id, tier, model, outcome, seconds). Nothing secret is stored or read here:
    /// "signed in" is the login fingerprint `AccountIdentity` reads, and the limits are the readings
    /// Spillover already keeps (`UsageStore`).
    public struct ClaudeAccounts {
        public static let defaultCap = 70.0

        /// One account's switch and cap.
        public struct Setting: Codable, Equatable, Sendable {
            public var on: Bool
            /// Percent of the limit used past which the account is not used; nil: `defaultCap`.
            public var cap: Double?

            public init(on: Bool = false, cap: Double? = nil) {
                self.on = on
                self.cap = cap
            }
        }

        struct File: Codable, Equatable {
            var accounts: [String: Setting] = [:]
        }

        /// One signed-in account as the front ends show it.
        public struct Status: Encodable, Equatable, Sendable {
            public let id: String
            /// Its name, with an email masked (`j***@example.com`).
            public let name: String
            public let on: Bool
            public let cap: Double
            /// Percent used on its fullest limit window now; nil when its limit is not known.
            public let used: Double?
            /// 100 minus `used`; nil when its limit is not known.
            public let left: Double?
            /// A run started now could go to it.
            public let available: Bool
            /// Why it is or is not available, for people.
            public let why: String
            /// Runs and failed runs in the last 7 days.
            public let runs7Days: Int
            public let failures7Days: Int
        }

        /// Runs on one account on one local day.
        public struct RunRow: Encodable, Equatable, Sendable {
            public let day: String
            /// The account's id; front ends show `name`.
            public let account: String
            public let name: String
            public var runs = 0
            public var failures = 0
        }

        public enum AccountError: Error, Equatable, LocalizedError {
            case noSuchAccount(String)
            case ambiguous(String)
            case notSignedIn(String)
            case badCap(String)
            /// The account's own Claude settings exist but cannot be read: its rules are not known.
            case unreadableSettings
            /// A path in one of its deny or ask rules cannot be carried over to the run unchanged in meaning.
            case untranslatableRule

            public var errorDescription: String? {
                switch self {
                case .noSuchAccount(let n): return "No signed-in account named '\(n)'. See: spillover delegate accounts"
                case .ambiguous(let n): return "More than one account is named '\(n)'. Use its id (spillover delegate accounts --json)."
                case .notSignedIn(let n): return "'\(n)' is not signed in to Claude. Sign it in under Accounts first."
                case .badCap(let c): return "'\(c)' is not a cap between 1 and 100 (percent of the limit used)."
                case .unreadableSettings: return "its Claude settings.json cannot be read, so its deny rules are not known"
                case .untranslatableRule: return "a path in one of its Claude deny or ask rules cannot be carried over safely"
                }
            }
        }

        let env: SBEnvironment

        public init(env: SBEnvironment) {
            self.env = env
        }

        var folder: URL { env.paths.root.appendingPathComponent("delegate", isDirectory: true) }
        var settingsFile: URL { folder.appendingPathComponent("claude-accounts.json") }
        public var ledger: URL { folder.appendingPathComponent("claude-runs.jsonl") }
        /// The settings a run on an account starts with: no hooks of the account's own.
        var childSettingsFile: URL { folder.appendingPathComponent("claude-child-settings.json") }

        // MARK: Settings

        public func settings() -> [String: Setting] { load().accounts }

        public func setting(_ id: String) -> Setting { settings()[id] ?? Setting() }

        /// Switches one account on or off. Only a signed-in account can be switched on.
        public func set(_ id: String, on: Bool) throws {
            if on, !isSignedIn(id) { throw AccountError.notSignedIn(id) }
            try change { file in
                var s = file.accounts[id] ?? Setting()
                s.on = on
                file.accounts[id] = s
            }
        }

        /// Sets one account's cap, in percent of its limit used (1-100).
        public func setCap(_ id: String, percent: Double) throws {
            guard percent.isFinite, percent >= 1, percent <= 100 else { throw AccountError.badCap(String(percent)) }
            try change { file in
                var s = file.accounts[id] ?? Setting()
                s.cap = percent == Self.defaultCap ? nil : percent
                file.accounts[id] = s
            }
        }

        /// The signed-in account `given` names: its name (any case) or its id.
        public func account(named given: String) throws -> Profile {
            let word = given.trimmingCharacters(in: .whitespaces)
            let signed = signedIn()
            if let p = signed.first(where: { $0.id == word }) { return p }
            let named = signed.filter { $0.displayName.lowercased() == word.lowercased() || Self.shown($0).lowercased() == word.lowercased() }
            if named.count > 1 { throw AccountError.ambiguous(word) }
            if let p = named.first { return p }
            if let p = profiles().first(where: { $0.id == word || $0.displayName.lowercased() == word.lowercased() }) {
                throw AccountError.notSignedIn(Self.shown(p))
            }
            throw AccountError.noSuchAccount(word)
        }

        // MARK: Reading

        /// Every signed-in account with its switch, cap, limit and runs, in Spillover's order.
        public func statuses(now: Date = Date()) -> [Status] {
            let settings = self.settings()
            let snapshots = readings()
            let policy = AutoPolicyStore(env: env).current()
            let week = Delegates.day(now.addingTimeInterval(-6 * 86400))
            let rows = runs(since: week)
            return signedIn().map { p in
                let s = settings[p.id] ?? Setting()
                let room = Self.room(snapshots[p.id], cap: s.cap ?? Self.defaultCap, policy: policy, now: now)
                let mine = rows.filter { $0.account == p.id }
                let why: String
                if !s.on {
                    why = "Off"
                } else {
                    why = room.why
                }
                return Status(
                    id: p.id, name: Self.shown(p), on: s.on, cap: s.cap ?? Self.defaultCap, used: room.used,
                    left: room.used.map { max(0, 100 - $0) }, available: s.on && room.usable, why: why,
                    runs7Days: mine.reduce(0) { $0 + $1.runs }, failures7Days: mine.reduce(0) { $0 + $1.failures })
            }
        }

        /// The account a run started now goes to: of the switched-on accounts under their cap, the
        /// one with the most limit left. Nil when there is none.
        public func pick(now: Date = Date()) -> Profile? { ranked(now: now).first }

        /// Every account a run could go to now, in the order to try them (`pick` first).
        public func ranked(now: Date = Date()) -> [Profile] {
            let settings = self.settings()
            let on = signedIn().filter { settings[$0.id]?.on == true }
            guard !on.isEmpty else { return [] }
            let snapshots = readings()
            let policy = AutoPolicyStore(env: env).current()
            return Self.rank(
                on.map { p in (p, Self.room(snapshots[p.id], cap: settings[p.id]?.cap ?? Self.defaultCap, policy: policy, now: now)) })
        }

        /// A failed run that failed because the account is out of room (its limit, a rate limit,
        /// or Claude overloaded), not because of the task. A timeout never counts.
        static func isOutOfRoom(_ result: CommandResult) -> Bool {
            guard !result.succeeded, !result.timedOut else { return false }
            let text = result.stdout + "\n" + result.stderr
            return text.range(
                of: #"(?i)(usage limit|limit reached|hit your( usage)? limit|rate.?limit|overloaded|too many requests|\b(429|529)\b)"#,
                options: .regularExpression) != nil
        }

        // MARK: Rules (tested)

        /// What an account's last limit reading says about delegating to it now.
        struct Room: Equatable {
            /// Percent used on the fullest 5-hour or weekly window; nil when not known.
            var used: Double?
            /// Where that window is heading at its pace so far (`PaceForecast`), in percent at the
            /// reset; only to break ties.
            var heading: Double
            var usable: Bool
            var why: String
        }

        /// An unknown limit is never taken for room: no reading, or one without a 5-hour or weekly
        /// window, makes the account unavailable.
        static func room(_ snapshot: UsageSnapshot?, cap: Double, policy: AutoPolicy, now: Date) -> Room {
            let windows = (snapshot?.windows ?? []).filter { $0.kind == .fiveHour || $0.kind == .sevenDay }
            guard let snapshot, !windows.isEmpty else {
                return Room(used: nil, heading: 100, usable: false, why: "Its limit is not known yet")
            }
            let used = windows.map { $0.effectivePercentage(at: now) }.max() ?? 0
            let heading = windows.map { w -> Double in
                switch PaceForecast.forecast(w, now: now)?.outlook {
                case .full?, .runsOut?: return 100
                case .lastsUntilReset(let projected)?: return projected
                case .idle?, .tooEarly?, nil: return w.effectivePercentage(at: now)
                }
            }.max() ?? used
            let shown = Int(used.rounded())
            if used >= cap {
                return Room(used: used, heading: heading, usable: false, why: "At its cap: \(shown)% used of \(Int(cap.rounded()))%")
            }
            if policy.capReached(snapshot, now: now) != nil {
                return Room(used: used, heading: heading, usable: false, why: "At the cap set for it under Accounts")
            }
            if policy.isOutOfRoom(snapshot, now: now) {
                return Room(used: used, heading: heading, usable: false, why: "Close to its limit")
            }
            return Room(used: used, heading: heading, usable: true, why: "\(100 - shown)% of its limit left")
        }

        /// The usable accounts, most limit left first; at equal room the one heading lower at its
        /// pace, then by name.
        static func rank(_ accounts: [(Profile, Room)]) -> [Profile] {
            accounts.filter { $0.1.usable && $0.1.used != nil }
                .sorted { a, b in
                    let (ua, ub) = (a.1.used ?? 100, b.1.used ?? 100)
                    if ua != ub { return ua < ub }
                    if a.1.heading != b.1.heading { return a.1.heading < b.1.heading }
                    return a.0.displayName < b.0.displayName
                }
                .map(\.0)
        }

        /// A name as the front ends and the command line show it: an email is masked.
        public static func shown(_ p: Profile) -> String {
            p.displayName.contains("@") ? Redaction.email(p.displayName) : p.displayName
        }

        // MARK: Runs

        /// Adds one row for a finished run. The ledger is owner-only.
        func record(account: String, tier: Tier, model: String, result: CommandResult, seconds: Double, at date: Date = Date()) {
            let outcome = result.timedOut ? "timeout" : result.succeeded ? "success" : "failure"
            let row: [String: Any] = [
                "ts": ISO8601DateFormatter().string(from: date), "account": account, "tier": tier.rawValue, "model": model,
                "outcome": outcome, "duration_s": (seconds * 1000).rounded() / 1000,
            ]
            guard (try? SafeFS.ensureDir(folder)) != nil else { return }
            let fd = open(ledger.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
            guard fd >= 0 else { return }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try? handle.write(contentsOf: Data((Delegates.json(row) + "\n").utf8))
        }

        /// Runs per account per local day, oldest first; `since` is a day (YYYY-MM-DD).
        public func runs(since: String? = nil) -> [RunRow] {
            let text = (try? String(contentsOf: ledger, encoding: .utf8)) ?? ""
            let names = Dictionary(profiles().map { ($0.id, Self.shown($0)) }, uniquingKeysWith: { a, _ in a })
            return Self.summarize(text, since: since, names: names)
        }

        static func summarize(_ text: String, since: String?, names: [String: String], timeZone: TimeZone = .current) -> [RunRow] {
            var rows: [String: RunRow] = [:]
            for line in text.split(whereSeparator: \.isNewline) {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                    let ts = obj["ts"] as? String, let date = Delegates.parseTimestamp(ts), let id = obj["account"] as? String
                else { continue }
                let d = Delegates.day(date, timeZone: timeZone)
                if let since, d < since { continue }
                let key = d + "|" + id
                var row = rows[key] ?? RunRow(day: d, account: id, name: names[id] ?? "removed account")
                row.runs += 1
                if obj["outcome"] as? String != "success" { row.failures += 1 }
                rows[key] = row
            }
            return rows.values.sorted { ($0.day, $0.name) < ($1.day, $1.name) }
        }

        // MARK: Private

        func profiles() -> [Profile] { (try? ProfileStore(env: env).all()) ?? [Profile.builtInDefault()] }

        /// Accounts that hold a Claude login now.
        func signedIn() -> [Profile] { profiles().filter { AccountIdentity.current($0, env: env) != nil } }

        func isSignedIn(_ id: String) -> Bool { signedIn().contains { $0.id == id } }

        /// Limit readings, leaving out one taken while an account held another login.
        private func readings() -> [String: UsageSnapshot] {
            let store = UsageStore(env: env)
            var out: [String: UsageSnapshot] = [:]
            for p in profiles() {
                guard let s = store.load(profileId: p.id), !s.isFromAnotherLogin(than: AccountIdentity.current(p, env: env)) else { continue }
                out[p.id] = s
            }
            return out
        }

        private func load() -> File {
            guard SafeFS.trustProblem(settingsFile, name: "delegate/claude-accounts.json") == nil,
                let data = try? Data(contentsOf: settingsFile)
            else { return File() }
            return (try? JSONDecoder().decode(File.self, from: data)) ?? File()
        }

        private func change(_ body: (inout File) throws -> Void) throws {
            try SafeFS.withLock(root: env.paths.root) {
                var file = load()
                try body(&file)
                file.accounts = file.accounts.filter { $0.value != Setting() }
                try SafeFS.ensureDir(folder)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try SafeFS.writeAtomic(try encoder.encode(file), to: settingsFile, mode: 0o600)
            }
        }

        /// Writes the settings runs on an account start with, when they differ.
        func writeChildSettings() throws {
            let data = Data("{\n  \"disableAllHooks\": true\n}\n".utf8)
            guard (try? Data(contentsOf: childSettingsFile)) != data else { return }
            try SafeFS.ensureDir(folder)
            try SafeFS.writeAtomic(data, to: childSettingsFile)
        }
    }

    /// The owner's Claude accounts as delegate targets.
    public var claudeAccounts: ClaudeAccounts { ClaudeAccounts(env: env) }

    /// Set in every delegated run's environment. Spillover's scanner leaves such a process alone
    /// (it is never a chat to move, resume or stop), and a run started from inside one never goes
    /// to a Claude account.
    static let runMarker = "SPILLOVER_DELEGATE_RUN"

    /// Set in a tier chat's environment when it starts on another account than its folder's (the
    /// folder's choice is `any`): the account's id. The scanner then counts the chat as that
    /// account's, so it is never moved or stopped as misplaced.
    public static let chatAccountKey = "SPILLOVER_CHAT_ACCOUNT"

    /// The Claude account a chat in a folder set to `tier` starts on, or nil when it goes to the
    /// providers as before. `own`: the folder's account, when it is switched on and under its cap.
    /// `any`: the switched-on account under its cap with the most limit left, among `limit` when the
    /// folder's Auto is limited to some accounts (`Route.autoAccounts`). Nothing while
    /// delegating is paused, with the model override, or for a chat started inside a delegated run.
    public func chatAccount(
        tier: Tier, folderAccount: Profile, accounts: TierAccounts, environment: [String: String],
        limit: [String]? = nil, at date: Date = Date()
    ) -> Profile? {
        guard accounts != .off, !isPaused, environment[Self.runMarker] == nil,
            (environment[Self.modelOverride] ?? "").isEmpty, (env.processEnv[Self.modelOverride] ?? "").isEmpty
        else { return nil }
        let ranked = ClaudeAccounts(env: env).ranked(now: date).filter { limit?.contains($0.id) != false }
        switch accounts {
        case .own: return ranked.first { $0.id == folderAccount.id }
        case .any: return ranked.first
        case .off: return nil
        }
    }

    /// The Claude model a tier's runs on an account use: the tier's own (`Route.claude`), else
    /// Haiku for Quick and Sonnet for Standard and Heavy.
    public func accountModel(_ tier: Tier) -> ClaudeModel {
        load().route(tier).claude ?? (tier == .quick ? .haiku : .sonnet)
    }

    /// The tool rules an account's own Claude settings forbid (`permissions.deny`) or ask about
    /// (`permissions.ask`, which a run nobody watches cannot answer: forbidden too). Only these are
    /// carried over: never its env, allow rules or hooks. No settings file: no rules. A file that
    /// cannot be read, or whose rules are not lists of text, throws: the account is not used.
    static func deniedRules(_ profile: Profile, env: SBEnvironment) throws -> [String] {
        let dir = profile.configDir.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? env.paths.defaultClaudeDir
        let file = dir.appendingPathComponent("settings.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        guard let data = try? Data(contentsOf: file),
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { throw ClaudeAccounts.AccountError.unreadableSettings }
        guard let permissions = root["permissions"] else { return [] }
        guard let p = permissions as? [String: Any] else { throw ClaudeAccounts.AccountError.unreadableSettings }
        var rules: [String] = []
        for key in ["deny", "ask"] {
            guard let list = p[key] else { continue }
            guard let texts = list as? [String] else { throw ClaudeAccounts.AccountError.unreadableSettings }
            rules += texts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        var seen = Set<String>()
        return try rules.map { try carried($0, settingsFolder: dir.standardizedFileURL.path) }.filter { seen.insert($0).inserted }
    }

    /// Tools whose rules name file paths (Claude's Read and Edit rules, and the tools they cover).
    static let pathTools: Set<String> = ["Read", "Edit", "Write", "MultiEdit", "NotebookEdit", "NotebookRead", "Glob", "Grep", "LS"]

    /// A rule as it must read on the command line. In a settings file, a path rule starting with a
    /// single `/` is relative to the folder holding that file; on the command line it would be read
    /// against the run folder instead, so it becomes absolute (`//<folder>/…`). `//` (absolute),
    /// `~/` (home) and plain or `./` paths (the run folder, as for the owner's own chats) keep their
    /// meaning and stay as written. A path with `..` in it, or a folder whose name holds pattern
    /// characters, cannot be rewritten without changing what it matches: the account is not used.
    static func carried(_ rule: String, settingsFolder: String) throws -> String {
        guard let open = rule.firstIndex(of: "("), rule.hasSuffix(")") else { return rule }
        let tool = String(rule[..<open])
        guard pathTools.contains(tool) else { return rule }
        let path = String(rule[rule.index(after: open)..<rule.index(before: rule.endIndex)])
        guard path.hasPrefix("/"), !path.hasPrefix("//") else { return rule }
        let unsafe = CharacterSet(charactersIn: "*?[]{}()!\\\n\r\0")
        guard settingsFolder.hasPrefix("/"), settingsFolder.rangeOfCharacter(from: unsafe) == nil,
            !path.split(separator: "/").contains(".."), !path.contains("\n"), !path.contains("\0")
        else { throw ClaudeAccounts.AccountError.untranslatableRule }
        let folder = settingsFolder.hasSuffix("/") ? String(settingsFolder.dropLast()) : settingsFolder
        return "\(tool)(/\(folder)\(path))"
    }

    /// An account run's command line. No `--bare`: that mode reads only an API key, never the
    /// account's own login. Instead no settings file is read but Spillover's own (`--setting-sources`
    /// empty: not the run folder's project or local settings, which could point the run elsewhere or
    /// widen its tools; the login is not a setting, so it still works), hooks are off, no MCP server
    /// starts, no slash command loads, and nothing is saved to the account's chats. A read-only run
    /// is also given only the read-only tools (`--tools`), not just allowed them.
    static func accountArguments(
        task: String, model: ClaudeModel, directory: String, settings: String, write: Bool, bash: Bool, tools: String?,
        denied: [String] = []
    ) -> [String] {
        var args = childArguments(
            task: task, model: model.rawValue, directory: directory, settings: settings, write: write, bash: bash, tools: tools)
        args.removeAll { $0 == "--bare" }
        args += ["--setting-sources", "", "--strict-mcp-config", "--no-session-persistence", "--disable-slash-commands"]
        if !write && !bash {
            let readOnly = Set(readOnlyTools.split(separator: ","))
            let asked = (tools ?? readOnlyTools).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            args += ["--tools", asked.filter { readOnly.contains(Substring($0)) }.joined(separator: ",")]
        }
        // The account's own deny and ask rules, one value each (a rule can hold commas and spaces).
        for rule in denied { args += ["--disallowedTools", rule] }
        return args
    }

    /// An account run's environment: what a shell needs, the account's own folder (as every launch
    /// sets it, `ProfileEnvironment`) and the run marker. No key, token or gateway address.
    static func accountEnvironment(base: [String: String], profile: Profile) -> [String: String] {
        let kept = ["PATH", "HOME", "USER", "LOGNAME", "SHELL", "TERM", "TMPDIR", "LANG", "TZ", "XDG_RUNTIME_DIR"]
        var e = base.filter { kept.contains($0.key) || $0.key.hasPrefix("LC_") }
        e = ProfileEnvironment.apply(profile, to: e)
        e[runMarker] = "1"
        e["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        return e
    }

    /// Runs `request` on `profile` with the tier's Claude model, and records the run.
    /// `denied`: the account's own deny and ask rules (`deniedRules`).
    func runOnAccount(_ request: Request, profile: Profile, denied: [String], directory: URL, claude: String, now: Date) throws -> CommandResult {
        let accounts = ClaudeAccounts(env: env)
        try accounts.writeChildSettings()
        let tier = request.tier ?? .standard
        let model = accountModel(tier)
        let args = Self.accountArguments(
            task: request.task, model: model, directory: directory.path, settings: accounts.childSettingsFile.path,
            write: request.write, bash: request.bash, tools: request.tools, denied: denied)
        let started = Date()
        var result = runner.run(
            claude, args, env: Self.accountEnvironment(base: env.processEnv, profile: profile), timeout: request.timeout, stdin: nil,
            directory: directory)
        result.stderr = Redaction.scrub(result.stderr)
        accounts.record(account: profile.id, tier: tier, model: model.rawValue, result: result, seconds: Date().timeIntervalSince(started), at: now)
        return result
    }
}
