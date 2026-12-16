import Foundation

/// The Orca bot the owner chose to get `spillover mcp-server --act` (the "ops bot"), kept in
/// `~/.spillover/mcp-server.json`. The only reader and writer of that file.
///
/// The act server starts only when all of these hold (`ActGuard`):
/// 1. an ops bot is set here (`spillover mcp-server ops-bot <name>`, run by the owner);
/// 2. the server was started with `--bot <name>` naming that bot (the line the owner gives
///    `orca bot tools add`);
/// 3. Orca confirms that the chat which started this process belongs to that bot: Orca's own
///    command answers for the calling chat from its session id and spawn token, checked by
///    Orca's server (not from the folder or anything a copied config carries), and its key
///    must equal the key Orca gives for the named bot, and the key saved when it was set.
/// A config copied into another bot's tools runs in that bot's chat, so Orca names that bot
/// and the server refuses. Run outside any bot's chat, Orca names no bot and it refuses.
public struct OpsBot {
    public struct Setting: Codable, Equatable, Sendable {
        public let name: String
        /// Orca's key for the bot's tools when it was set (unique per bot).
        public let key: String
        public let setAt: Date
        /// The folder the bot's chats run in (Orca's bots folder, named after the bot).
        public var folder: String?
        /// The delegate tier whose models the bot's chats run on through the gateway.
        public var tier: Delegates.Tier?

        /// The tier the bot runs on: Quick unless set.
        public var gatewayTier: Delegates.Tier { tier ?? .quick }
    }

    struct File: Codable, Equatable {
        var opsBot: Setting?
    }

    private let env: SBEnvironment
    public init(env: SBEnvironment) { self.env = env }

    public var file: URL { env.paths.root.appendingPathComponent("mcp-server.json") }

    /// Where Orca keeps a bot's folder: `~/.orca/bots/<its name, as Orca writes it>`.
    public func botFolder(_ name: String) -> URL {
        env.home.appendingPathComponent(".orca/bots", isDirectory: true).appendingPathComponent(Insights.botSlug(name), isDirectory: true)
    }

    public func current() -> Setting? { load().opsBot }

    /// Names the ops bot, after Orca confirms a bot of that name exists (`key` from Orca).
    public func set(name: String, key: String, folder: String?, tier: Delegates.Tier? = nil, now: Date = Date()) throws -> Setting {
        let setting = Setting(name: name, key: key, setAt: now, folder: folder, tier: tier)
        try save(File(opsBot: setting))
        return setting
    }

    public func clear() throws {
        try save(File(opsBot: nil))
    }

    /// The exact line the owner runs to give the ops bot the act server.
    public static func addCommand(spillover: String, bot: String) -> String {
        "orca bot tools add \(shellQuote("\(spillover) mcp-server --act --bot \(shellQuote(bot))")) --name spillover-ops --bot \(shellQuote(bot))"
    }

    public static func shellQuote(_ s: String) -> String {
        if !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_./:@".contains($0)) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func load() -> File {
        guard SafeFS.trustProblem(file, name: "mcp-server.json") == nil, let data = try? Data(contentsOf: file) else { return File() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(File.self, from: data)) ?? File()
    }

    private func save(_ value: File) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        try SafeFS.withLock(root: env.paths.root) {
            try SafeFS.ensureDir(env.paths.root)
            try SafeFS.writeAtomic(data, to: file)
        }
    }
}

/// Whether `spillover mcp-server --act` may start (see `OpsBot`). Pure: the two answers from
/// Orca come in as closures, so tests give their own.
public enum ActGuard {
    public enum Refusal: Error, Equatable, LocalizedError {
        case noOpsBot
        case noBotGiven
        case notTheOpsBot(given: String, opsBot: String)
        case orcaCannotConfirm(String)
        case otherBot
        case opsBotChanged

        public var errorDescription: String? {
            switch self {
            case .noOpsBot:
                return "No ops bot is set. The owner sets one with: spillover mcp-server ops-bot <bot name>"
            case .noBotGiven:
                return "--act needs --bot <ops bot name>, as in the line spillover mcp-server ops-bot prints."
            case .notTheOpsBot(let given, let ops):
                return "'\(McpServer.printable(given))' is not the ops bot ('\(McpServer.printable(ops))'); act tools are only for the ops bot."
            case .orcaCannotConfirm(let why):
                return "Orca could not confirm which bot started this server (\(why)), so act tools stay off. Start it from the ops bot's tools in Orca."
            case .otherBot:
                return "Orca says another bot started this server, not the ops bot; act tools stay off. A copied config does not carry the ops bot's identity."
            case .opsBotChanged:
                return "The bot with the ops bot's name is not the one set as ops bot (it was removed or recreated). The owner sets it again: spillover mcp-server ops-bot <bot name>"
            }
        }
    }

    /// - Parameters:
    ///   - bot: the `--bot` value the server was started with.
    ///   - setting: the ops bot as set.
    ///   - callerKey: asks Orca for the key of the bot whose chat started this process.
    ///   - keyOfBot: asks Orca for the key of a bot by name.
    public static func check(
        bot: String?, setting: OpsBot.Setting?, callerKey: () throws -> String, keyOfBot: (String) throws -> String
    ) -> Refusal? {
        guard let setting else { return .noOpsBot }
        guard let bot, !bot.isEmpty else { return .noBotGiven }
        guard bot == setting.name else { return .notTheOpsBot(given: bot, opsBot: setting.name) }
        let caller: String
        do { caller = try callerKey() } catch { return .orcaCannotConfirm(reason(error)) }
        let named: String
        do { named = try keyOfBot(setting.name) } catch { return .orcaCannotConfirm(reason(error)) }
        guard named == setting.key else { return .opsBotChanged }
        guard caller == named else { return .otherBot }
        return nil
    }

    static func reason(_ error: Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        return McpServer.printable(Redaction.scrub(text), limit: 320)
    }
}
