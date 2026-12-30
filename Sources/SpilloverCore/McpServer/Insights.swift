import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// What `spillover mcp-server` reports, built from the data the CLI's `--json` commands read:
/// `StateReport.build` (accounts, limits, forecasts, stopped chats), `FrontEndCommands.usage`
/// (local token totals per folder), the launch log, the Herdr-to-Orca move records and the
/// delegate ledger. The rules here are pure and tested; `Insights.live` gathers the inputs.
///
/// Never in a result: chat text or titles, conversation contents, full email addresses, tokens,
/// keys, MCP server entries or headers.
public enum Insights {
    // MARK: Accounts

    /// An account as the tools name it (`AccountIds.shown`).
    public struct AccountRef: Encodable, Equatable, Sendable {
        public let name: String
    }

    /// How the tools name accounts: by the account's name, with any email in it masked. Where the
    /// name alone does not tell (two accounts share it, or it is a word such as `auto` or another
    /// account's id) a code follows in brackets: `acct-` and 12 hex digits of an HMAC-SHA256 of the
    /// id under a random key kept for this install (`~/.spillover/mcp-server.key`, mode 600). An id
    /// itself is never shown: it is made from the first name, so it can spell out an email. Tools
    /// that take an account accept what is shown, the name, or the code.
    public struct AccountIds: Sendable {
        public let profiles: [Profile]
        /// Ids of accounts that were removed but are still named somewhere, such as in a route.
        let removed: [String]
        let key: Data
        private let names: [String: String]

        public init(profiles: [Profile], removed: [String] = [], key: Data) {
            self.profiles = profiles
            self.removed = removed
            self.key = key
            let plain = profiles.map { Self.plainName($0) }
            var names: [String: String] = [:]
            for (p, name) in zip(profiles, plain) {
                let word = name.lowercased()
                let shared = plain.filter { $0.lowercased() == word }.count > 1
                let taken = word != p.id && (["auto", "none", "all", Profile.defaultID].contains(word) || profiles.contains { $0.id == word })
                let odd = name.isEmpty || word.contains("acct-")
                names[p.id] = shared || taken || odd ? (name.isEmpty ? "" : name + " ") + "(\(Self.code(p.id, key: key)))" : name
            }
            self.names = names
        }

        /// The account as an answer names it.
        public func shown(_ id: String) -> String {
            id == Profile.autoID ? id : names[id] ?? "removed account (\(code(id)))"
        }

        func code(_ id: String) -> String { Self.code(id, key: key) }

        private static func code(_ id: String, key: Data) -> String {
            if id == Profile.defaultID { return id }
            let mac = HMAC<SHA256>.authenticationCode(for: Data(id.utf8), using: SymmetricKey(data: key))
            return "acct-" + mac.prefix(6).map { String(format: "%02x", $0) }.joined()
        }

        private static func plainName(_ p: Profile) -> String {
            maskingEmails(McpServer.printable(p.displayName)).trimmingCharacters(in: .whitespaces)
        }

        public struct NoSuchAccount: Error, LocalizedError, Equatable { public let errorDescription: String? }

        /// The account id a tool was given, by the account's name (in any case), its code, or both
        /// as `shown` writes them. An id itself is taken too.
        public func id(given: String) throws -> String {
            let given = given.trimmingCharacters(in: .whitespaces)
            if given == Profile.autoID { return given }
            if let p = profiles.first(where: { shown($0.id) == given || code($0.id) == given }) { return p.id }
            for same in [{ $0 == given }, { $0.lowercased() == given.lowercased() }] as [(String) -> Bool] {
                let found = profiles.filter { same($0.displayName) || same(Self.plainName($0)) }
                if found.count == 1 { return found[0].id }
                if found.count > 1 {
                    throw NoSuchAccount(errorDescription: "More than one account has that name. Use one of: \(found.map { shown($0.id) }.joined(separator: ", ")).")
                }
            }
            if let p = profiles.first(where: { $0.id == given }) { return p.id }
            throw NoSuchAccount(errorDescription: "No account has that name. The accounts are: \(profiles.map { shown($0.id) }.joined(separator: ", ")).")
        }

        public func ref(_ id: String) -> AccountRef { AccountRef(name: shown(id)) }

        /// A tool's answer as it goes out: times local, and every account id and email still in it
        /// hidden. Each answer passes here last, so one that a report or a message carries along
        /// does not get out.
        func hiding(_ value: Any, zone: TimeZone = .current) throws -> Any {
            if let text = value as? String { return hiding(text: text, zone: zone) }
            guard let value = value as? Encodable else { return value }
            let json = try JSONDecoder().decode(JSONValue.self, from: Data(McpServer.encodeJSON(value, zone: zone).utf8))
            let ids = Set(hideable + [Profile.defaultID])
            return json.mapStrings { key, text in
                let isAccount = key == "account" || key?.lowercased().hasSuffix("profileid") == true
                return isAccount && ids.contains(text) ? shown(text) : hiding(text: text, zone: zone)
            }
        }

        /// Only where a message names an account: 'id', its folder under profiles/, an "account"
        /// in JSON text. An id can be a plain word, which elsewhere is just that word. An email
        /// that is part of a path stays, so the folder can still be used.
        func hiding(text: String, zone: TimeZone = .current) -> String {
            var out = text
            for id in hideable {
                let i = NSRegularExpression.escapedPattern(for: id)
                let inJSON = String(McpServer.text(JSONValue.string(shown(id))).dropFirst().dropLast())
                for (before, after, name) in [
                    ("'", "'", shown(id)), (#"/profiles\\?/"#, "(?![A-Za-z0-9-])", code(id)), (#""account"\s*:\s*""#, "\"", inJSON),
                ] {
                    out = out.replacingOccurrences(
                        of: "(\(before))\(i)(\(after))", with: "$1\(NSRegularExpression.escapedTemplate(for: name))$2", options: .regularExpression)
                }
            }
            return LocalTime.localizing(Self.maskingEmails(out), zone: zone)
        }

        private static func maskingEmails(_ text: String) -> String {
            text.replacingOccurrences(
                of: #"(?<![A-Za-z0-9._%+/-])([A-Za-z0-9._%+-])[A-Za-z0-9._%+-]*(@[A-Za-z0-9-]+\.[A-Za-z0-9.-]*[A-Za-z0-9])"#,
                with: "$1***$2", options: .regularExpression)
        }

        private var hideable: [String] { (profiles.map(\.id) + removed).filter { $0 != Profile.defaultID && $0 != Profile.autoID } }

        public static func keyFile(home: URL) -> URL {
            home.appendingPathComponent(".spillover/mcp-server.key")
        }

        /// This install's key, made on first use.
        public static func key(home: URL) throws -> Data {
            let file = keyFile(home: home)
            if let data = try? Data(contentsOf: file), data.count >= 32 { return data }
            var rng = SystemRandomNumberGenerator()
            let data = Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &rng) })
            try SafeFS.ensureDir(file.deletingLastPathComponent())
            guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return data
        }
    }

    /// One limit window: how much is used and left, when it resets, and where it is heading.
    public struct WindowLeft: Encodable, Equatable, Sendable {
        public let kind: String
        public let usedPercent: Double
        public let leftPercent: Double
        public let resetsAt: Date
        /// tooEarly, idle, full, lastsUntilReset or runsOut (see `forecastMethod`).
        public let outlook: String?
        /// Percent of the window used per hour so far (used / hours since the window started).
        public let burnPerHour: Double?
        public let runsOutAt: Date?
        /// Hours from now until the limit at this rate, when it is reached before the reset.
        public let hoursToLimit: Double?
        /// Percent used at the reset, when the limit is not reached first.
        public let projectedAtReset: Double?
        /// A cap the owner set below 100%, and whether it is reached.
        public let capPercent: Double?
        public let capReached: Bool
    }

    public static let forecastMethod = """
        Each limit window's rate is its average so far: percent used divided by the time since the \
        window started. At that rate the window either runs out (runsOutAt, hoursToLimit) before its \
        reset or ends at projectedAtReset. No run-out is predicted early in a window, when the average \
        is still noisy (outlook tooEarly). Readings come from Claude's limits as last captured \
        (capturedAt); a window that already reset shows no forecast until the next capture.
        """

    public static func windows(_ usage: StateReport.Usage?, now: Date) -> [WindowLeft] {
        guard let usage else { return [] }
        return usage.windows.map { w in
            let f = w.forecast
            let hours = f.map { $0.elapsedFraction > 0 ? Self.hoursElapsed($0) : 0 } ?? 0
            let burn = f.flatMap { $0.outlook == "tooEarly" || hours <= 0 ? nil : round2($0.used / hours) }
            let toLimit = f?.runsOutAt.map { max(0, round2($0.timeIntervalSince(now) / 3600)) }
            return WindowLeft(
                kind: w.kind, usedPercent: round2(w.used), leftPercent: round2(max(0, 100 - w.used)), resetsAt: w.resetsAt,
                outlook: f?.outlook, burnPerHour: burn, runsOutAt: f?.runsOutAt, hoursToLimit: toLimit,
                projectedAtReset: f?.projected.map(round2), capPercent: w.cap, capReached: w.capReached)
        }
    }

    static func hoursElapsed(_ f: StateReport.Forecast) -> Double {
        let length = f.resetsAt.timeIntervalSince(f.windowStart)
        return length * f.elapsedFraction / 3600
    }

    /// One account's limits now.
    public struct AccountLimits: Encodable, Equatable, Sendable {
        public let account: AccountRef
        public let isDefault: Bool
        public let capturedAt: Date?
        public let outOfRoom: Bool
        public let runningChats: Int
        public let windows: [WindowLeft]
    }

    public struct Forecast: Encodable, Equatable, Sendable {
        public let method: String
        public let accounts: [AccountLimits]
    }

    public static func forecast(_ report: StateReport, ids: AccountIds, now: Date) -> Forecast {
        Forecast(method: forecastMethod, accounts: report.accounts.map { limits($0, ids: ids, now: now) })
    }

    private static func limits(_ a: StateReport.Account, ids: AccountIds, now: Date) -> AccountLimits {
        AccountLimits(
            account: ids.ref(a.id), isDefault: a.isDefault, capturedAt: a.usage?.capturedAt,
            outOfRoom: a.usage?.outOfRoom ?? false, runningChats: a.running, windows: windows(a.usage, now: now))
    }

    // MARK: Which account am I on

    public struct Here: Encodable, Equatable, Sendable {
        /// The computer this is all on.
        public let computer: Computer
        public let folder: String
        /// routed, unrouted (the normal login) or refused.
        public let kind: String
        public let account: AccountRef?
        /// The assigned folder that decides it, when one does.
        public let via: String?
        public let auto: Bool
        /// The only accounts Auto uses here; left out when it may use every account.
        public let autoAccounts: ChosenAccounts?
        public let message: String?
        /// What the folder's chats run on: the setting, the folder it is set on, and the model a
        /// chat started now gets.
        public let runsOn: FolderModels.Report
        public let limits: AccountLimits?
        /// Claude chats running in this folder or below: pid, folder, account and state only.
        public let chats: [Chat]
    }

    /// The accounts a folder's Auto is limited to (`AutoAccounts`), by name.
    public struct ChosenAccounts: Encodable, Equatable, Sendable {
        public struct Account: Encodable, Equatable, Sendable {
            public let name: String
            /// Why Auto ignores it: removed, signedOut, folderMissing or notInOrder.
            public let problem: AutoAccounts.Problem?
            /// Auto may move chats into it.
            public let receivesMoves: Bool
            public let full: Bool
        }

        /// The folder the choice is set on.
        public let setOn: String
        public let accounts: [Account]
        public let allFull: Bool
        public let roomAt: Date?
        public let notes: [String]

        init(_ a: AutoAccounts, ids: AccountIds) {
            setOn = a.folder
            accounts = a.accounts.map { Account(name: ids.shown($0.id), problem: $0.problem, receivesMoves: $0.receivesMoves, full: $0.full) }
            allFull = a.allFull
            roomAt = a.roomAt
            notes = a.notes
        }
    }

    public struct Chat: Encodable, Equatable, Sendable {
        public let pid: Int32
        public let folder: String?
        public let account: String?
        public let state: String
        /// Set when the chat runs in an Orca chat.
        public let orca: Bool
    }

    public static func here(
        computer: Computer, folder: String, resolved r: StateReport.Resolved, runsOn: FolderModels.Report, report: StateReport,
        ids: AccountIds, now: Date, autoAccounts: AutoAccounts? = nil
    ) -> Here {
        let accountId = r.kind == "unrouted" ? Profile.defaultID : r.profileId
        let limits = accountId.flatMap { id in report.accounts.first { $0.id == id } }.map { limits($0, ids: ids, now: now) }
        let chats = report.sessions
            .filter { s in s.cwd.map { ChatMover.isInside($0, folder: folder, caseInsensitive: false) } ?? false }
            .map { Chat(pid: $0.pid, folder: $0.cwd, account: $0.actualProfileId.map { ids.shown($0) }, state: $0.state, orca: $0.orca != nil) }
        return Here(
            computer: computer, folder: folder, kind: r.kind, account: accountId.map { ids.ref($0) }, via: r.via, auto: r.auto,
            autoAccounts: autoAccounts.map { ChosenAccounts($0, ids: ids) }, message: r.message, runsOn: runsOn, limits: limits, chats: chats)
    }

    // MARK: Usage per account and per bot

    public struct Usage: Encodable, Equatable, Sendable {
        public let days: Int
        public let accounts: [AccountUsage]
        public let bots: [BotUsage]
        public let note: String
    }

    public struct AccountUsage: Encodable, Equatable, Sendable {
        public let account: AccountRef
        public let tokens: Int
        public let inputTokens: Int
        public let outputTokens: Int
        public let messages: Int
        public let costUSD: Double?
    }

    public struct BotUsage: Encodable, Equatable, Sendable {
        public let bot: String
        public let folder: String
        /// The account new chats in the bot's folder start on now.
        public let account: AccountRef?
        public let tokens: Int
        /// Tokens per account the bot's chats used in the period, most first.
        public let byAccount: [Share]
    }

    public struct Share: Encodable, Equatable, Sendable {
        public let account: String
        public let tokens: Int
    }

    /// An Orca bot and the folder its chats run in.
    public struct BotFolder: Equatable, Sendable {
        public let name: String
        public let folder: String
        public init(name: String, folder: String) {
            self.name = name
            self.folder = folder
        }
    }

    /// How Orca names a bot's folder: its name in lower case, every other run of characters a `-`.
    public static func botSlug(_ name: String) -> String {
        var out = ""
        var dash = false
        for ch in name.lowercased() {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                out.append(ch)
                dash = false
            } else if !dash, !out.isEmpty {
                out.append("-")
                dash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    /// The bots' folders under Orca's bots folder: named after the bots Orca lists, else after the folder.
    public static func botFolders(root: URL, names: [String]) -> [BotFolder] {
        let dirs = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        let bySlug = Dictionary(names.map { (botSlug($0), $0) }, uniquingKeysWith: { a, _ in a })
        return dirs.compactMap { d in
            var isDir: ObjCBool = false
            let path = root.appendingPathComponent(d).path
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return BotFolder(name: bySlug[d] ?? d, folder: path)
        }
    }

    public static func usage(
        _ summaries: [UsageSummary], days: Int, ids: AccountIds, bots: [BotFolder], account: (String) -> String?
    ) -> Usage {
        let accounts = summaries.map { s in
            AccountUsage(
                account: ids.ref(s.profileId), tokens: s.total.total, inputTokens: s.total.input,
                outputTokens: s.total.output, messages: s.total.messages, costUSD: s.costUSD)
        }.sorted { $0.tokens > $1.tokens }
        let botRows = bots.map { b in
            var per: [String: Int] = [:]
            for s in summaries {
                for f in s.byFolder where ChatMover.isInside(f.name, folder: b.folder, caseInsensitive: false) {
                    per[s.profileId, default: 0] += f.tokens
                }
            }
            let shares = per.map { Share(account: ids.shown($0.key), tokens: $0.value) }.sorted { ($0.tokens, $1.account) > ($1.tokens, $0.account) }
            return BotUsage(
                bot: b.name, folder: b.folder, account: account(b.folder).map { ids.ref($0) },
                tokens: shares.reduce(0) { $0 + $1.tokens }, byAccount: shares)
        }.sorted { ($0.tokens, $1.bot) > ($1.tokens, $0.bot) }
        return Usage(
            days: days, accounts: accounts, bots: botRows,
            note: "Tokens from the local Claude Code session logs of each account over the last \(days) days; a bot's tokens are its folder's.")
    }

    // MARK: Moves, resumes and limit stops

    public struct Event: Encodable, Equatable, Sendable {
        public let at: Date
        /// move (a chat continued on another account), moveToOrca (a Herdr chat moved into Orca),
        /// limitStop (a chat stopped at a limit), resume (Spillover continued it) or capRefused
        /// (a chat did not start: its account was at the owner's cap).
        public let kind: String
        public let folder: String?
        public let from: String?
        public let to: String?
        public let outcome: String?
    }

    public struct Timeline: Encodable, Equatable, Sendable {
        public let events: [Event]
        public let more: Bool
    }

    /// One launch log line as (time, account, result, folder), or nil for a malformed line.
    public static func launchLine(_ line: String) -> (at: Date, profile: String, result: String, cwd: String)? {
        let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, let at = ISO8601DateFormatter().date(from: parts[0]),
            parts[2].hasPrefix("profile="), parts[3].hasPrefix("result="), parts[4].hasPrefix("cwd=")
        else { return nil }
        return (at, String(parts[2].dropFirst(8)), String(parts[3].dropFirst(7)), String(parts[4].dropFirst(4)))
    }

    public static func timeline(
        launchLog: [String], stopped: [StateReport.StoppedChat], orcaMoves: [ConnectionMoveRecord], since: Date?, limit: Int,
        ids: AccountIds
    ) -> Timeline {
        var events: [Event] = []
        for raw in launchLog {
            guard let l = launchLine(raw) else { continue }
            let steps = l.result.split(separator: "+").map(String.init)
            if let handoff = steps.first(where: { $0.hasPrefix("handoff:") }) {
                events.append(
                    Event(at: l.at, kind: "move", folder: l.cwd, from: String(handoff.dropFirst(8)), to: l.profile, outcome: "started"))
            } else if steps.first == "refused:capped" {
                events.append(Event(at: l.at, kind: "capRefused", folder: l.cwd, from: nil, to: l.profile, outcome: "refused"))
            }
        }
        for s in stopped {
            events.append(Event(at: s.stoppedAt, kind: "limitStop", folder: s.cwd, from: s.profileId, to: nil, outcome: s.pausedAtCap ? "cap" : "limit"))
            if let tried = s.attemptedAt {
                events.append(
                    Event(at: tried, kind: "resume", folder: s.cwd, from: s.profileId, to: s.targetProfileId ?? s.profileId,
                        outcome: s.outcome ?? "tried"))
            }
        }
        for m in orcaMoves {
            events.append(
                Event(at: m.finishedAt ?? m.startedAt, kind: "moveToOrca", folder: m.folder, from: "herdr", to: "orca",
                    outcome: m.status.rawValue))
        }
        let shown = { (id: String?) in id.map { ids.shown($0) } }
        events = events.map { $0.kind == "moveToOrca" ? $0 : Event(at: $0.at, kind: $0.kind, folder: $0.folder, from: shown($0.from), to: shown($0.to), outcome: $0.outcome) }
        let kept = events.filter { since == nil || $0.at >= since! }
            .sorted { ($0.at, $0.kind) > ($1.at, $1.kind) }
        return Timeline(events: Array(kept.prefix(limit)), more: kept.count > limit)
    }

    // MARK: Delegate spend

    public struct Spend: Encodable, Equatable, Sendable {
        public let since: String
        /// The night window, local time (from the delegate settings).
        public let nightStart: String
        public let nightEnd: String
        /// The zone of those times.
        public let zone: String
        public let day: Window
        public let night: Window
        public let byModel: [ModelSpend]
        public let note: String
        /// Runs on the owner's own Claude accounts in the period, by account name (most first).
        /// They ran on the Claude plan, so they are not in the windows above.
        public var claudeAccounts: [AccountRuns] = []
    }

    public struct AccountRuns: Encodable, Equatable, Sendable {
        public let account: String
        public var runs = 0
        public var failures = 0
    }

    /// Runs per account from the per-day rows, named with `name` (never an id).
    public static func accountRuns(_ rows: [Delegates.ClaudeAccounts.RunRow], name: (String) -> String) -> [AccountRuns] {
        var out: [String: AccountRuns] = [:]
        for r in rows {
            let n = name(r.account)
            var a = out[n] ?? AccountRuns(account: n)
            a.runs += r.runs
            a.failures += r.failures
            out[n] = a
        }
        return out.values.sorted { ($0.runs, $1.account) > ($1.runs, $0.account) }
    }

    public struct Window: Encodable, Equatable, Sendable {
        public var calls = 0
        public var failures = 0
        public var inputTokens = 0
        public var outputTokens = 0
        /// Tokens these calls ran on other providers' models instead of the Claude plan.
        public var tokensOffClaude: Int { inputTokens + outputTokens }

        enum CodingKeys: String, CodingKey { case calls, failures, inputTokens, outputTokens, tokensOffClaude }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(calls, forKey: .calls)
            try c.encode(failures, forKey: .failures)
            try c.encode(inputTokens, forKey: .inputTokens)
            try c.encode(outputTokens, forKey: .outputTokens)
            try c.encode(tokensOffClaude, forKey: .tokensOffClaude)
        }
    }

    public struct ModelSpend: Encodable, Equatable, Sendable {
        public let model: String
        public let day: Window
        public let night: Window
    }

    /// Splits the delegate ledger (one JSON object per call, as `spillover delegate usage` reads
    /// it) by the night window. Media calls are left out, as there.
    public static func spend(ledger: String, since: Date, nightStart: String, nightEnd: String, timeZone: TimeZone = .current) -> Spend {
        var day = Window()
        var night = Window()
        var models: [String: (Window, Window)] = [:]
        for line in ledger.split(whereSeparator: \.isNewline) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                let ts = obj["ts"] as? String, let date = Delegates.parseTimestamp(ts), date >= since
            else { continue }
            if let type = obj["call_type"] as? String, Delegates.MediaKind(callType: type) != nil { continue }
            let model = obj["model"] as? String ?? "?"
            let isNight = Delegates.isNight(date, start: nightStart, end: nightEnd, timeZone: timeZone)
            func add(_ w: inout Window) {
                w.calls += 1
                if obj["outcome"] as? String != "success" { w.failures += 1 }
                w.inputTokens += obj["input_tokens"] as? Int ?? 0
                w.outputTokens += obj["output_tokens"] as? Int ?? 0
            }
            var pair = models[model] ?? (Window(), Window())
            if isNight {
                add(&night)
                add(&pair.1)
            } else {
                add(&day)
                add(&pair.0)
            }
            models[model] = pair
        }
        return Spend(
            since: Delegates.day(since, timeZone: timeZone), nightStart: nightStart, nightEnd: nightEnd,
            zone: LocalTime.zoneText(timeZone, at: since), day: day, night: night,
            byModel: models.map { ModelSpend(model: $0.key, day: $0.value.0, night: $0.value.1) }
                .sorted { ($0.day.tokensOffClaude + $0.night.tokensOffClaude, $1.model) > ($1.day.tokensOffClaude + $1.night.tokensOffClaude, $0.model) },
            note: "Every delegated call ran on another provider's model through Spillover's gateway, so its tokens are tokens the Claude plan did not spend. The ledger has no prices, so savings are counted in tokens.")
    }

    // MARK: Delegates now

    /// Whether work can be delegated now, and which folders' chats run on something else than
    /// Claude as usual.
    public struct DelegatesNow: Encodable, Equatable, Sendable {
        /// The rest in a few sentences.
        public let summary: String
        /// `running` or `paused` (`spillover delegate pause`).
        public let delegating: String
        public let gateway: GatewayNow
        /// Every folder with a model or tier of its own; it counts for the folders below it too.
        public let folders: [FolderNow]
        /// Why the folders' settings can't be used, when they can't.
        public let problem: String?
        /// The signed-in Claude accounts, by name: runs go to a switched-on one under its cap first.
        public var claudeAccounts: [ClaudeAccountNow] = []
    }

    public struct ClaudeAccountNow: Encodable, Equatable, Sendable {
        public let account: String
        /// Switched on for delegated runs (every account is off until switched on).
        public let on: Bool
        public let capPercent: Double
        /// Nil when its limit is not known (then it is not used).
        public let leftPercent: Double?
        /// A run started now could go to it.
        public let available: Bool
        public let why: String
    }

    /// The accounts as `delegates_status` shows them, named with `name` (never an id).
    public static func claudeAccountsNow(_ list: [Delegates.ClaudeAccounts.Status], name: (String) -> String) -> [ClaudeAccountNow] {
        list.map {
            ClaudeAccountNow(
                account: name($0.id), on: $0.on, capPercent: $0.cap, leftPercent: $0.left.map(round2), available: $0.available, why: $0.why)
        }
    }

    /// One sentence on where runs go first; nil while no account is switched on.
    static func accountsSentence(_ list: [ClaudeAccountNow], paused: Bool) -> String? {
        let on = list.filter(\.on)
        if on.isEmpty { return nil }
        let names = on.map(\.account).joined(separator: ", ")
        if paused { return "Claude accounts switched on for delegated runs: \(names)." }
        if let next = on.filter(\.available).max(by: { ($0.leftPercent ?? 0) < ($1.leftPercent ?? 0) }) {
            return "Claude accounts switched on for delegated runs: \(names); the next run goes to \(next.account)."
        }
        return "Claude accounts switched on for delegated runs: \(names); none is under its cap with a known limit, so runs go to the providers."
    }

    public struct GatewayNow: Encodable, Equatable, Sendable {
        public let answering: Bool
        /// `answering`, `not answering` (it runs), `stopped` or `not installed`.
        public let state: String
        public let startedAt: Date?
        /// `systemd` or `launchd`.
        public let keptRunningBy: String?
        public let note: String?
    }

    public struct FolderNow: Encodable, Equatable, Sendable {
        public let folder: String
        /// `Quick tier`, `Claude Haiku`, `Claude as usual`, ...
        public let runsOn: String
        /// It is a delegate tier: its chats go to other providers' models.
        public let delegateTier: Bool
        /// The model a chat started there now gets; nil when Claude picks it.
        public let modelNow: String?
    }

    public static func delegatesNow(
        paused: Bool, gateway g: Delegates.GatewayStatus, folders: [(choice: FolderModels.Choice, report: FolderModels.Report)], problem: String?,
        accounts: [ClaudeAccountNow] = []
    ) -> DelegatesNow {
        let state = g.answering ? "answering" : g.running ? "not answering" : g.installed ? "stopped" : "not installed"
        let rows = folders.map { f in
            var isTier = false
            if case .tier = f.choice.model { isTier = true }
            return FolderNow(folder: f.choice.folder, runsOn: f.choice.model.title, delegateTier: isTier, modelNow: f.report.model)
        }
        let tiers = rows.filter(\.delegateTier), others = rows.filter { !$0.delegateTier }
        func list(_ rows: [FolderNow]) -> String { rows.map { "\($0.folder) (\($0.runsOn))" }.joined(separator: ", ") }
        let gateway = ["answering": "The gateway is up and answers.", "not answering": "The gateway runs but does not answer.",
            "stopped": "The gateway is stopped.", "not installed": "The gateway is not installed."][state]!
        let summary = [
            paused ? "Delegating is paused." : "Delegating is not paused.", accountsSentence(accounts, paused: paused), gateway,
            tiers.isEmpty ? "No folder is set to run on a delegate tier." : "Folders set to run on a delegate tier: \(list(tiers)).",
            others.isEmpty ? nil : "Folders with another setting: \(list(others)).",
            "Every other folder runs Claude as usual.",
        ].compactMap { $0 }.joined(separator: " ")
        var now = DelegatesNow(
            summary: summary, delegating: paused ? "paused" : "running",
            gateway: GatewayNow(
                answering: g.answering, state: state, startedAt: g.startedAt.map { Date(timeIntervalSince1970: $0) },
                keptRunningBy: g.service, note: g.serviceNote),
            folders: rows, problem: problem)
        now.claudeAccounts = accounts
        return now
    }

    static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
}
