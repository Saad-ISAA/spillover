import Foundation

/// The Orca bot the owner chose to get `spillover mcp-server --act` (the "ops bot"), kept in
/// `~/.spillover/mcp-server.json`. The only reader and writer of that file.
///
/// The act server starts only when all of these hold (`ActGuard`):
/// 1. an ops bot is set here (`spillover mcp-server ops-bot <name>`, run by the owner);
/// 2. the server was started with `--bot <name>` naming that bot (the line the owner gives
///    `orca bot tools add`);
/// 3. Orca confirms that the chat which started this process belongs to that bot: Orca's own
///    command answers for the calling chat from its session (not from the folder or anything a
///    copied config carries), it must name this bot, only one bot may have that name, and that
///    bot's id must be the one saved when it was set.
/// 4. the chat runs with the ops bot's limit, which the launcher gives it (`OpsLimit`).
/// A config copied into another bot's tools runs in that bot's chat, so Orca names that bot
/// and the server refuses. Run outside any bot's chat, Orca names no bot and it refuses.
public struct OpsBot {
    public struct Setting: Codable, Equatable, Sendable {
        public let name: String
        /// Orca's key for the bot's tools when it was set (unique per bot).
        public let key: String
        /// Orca's id for the bot. Nil when it was set before ids were kept: the act server adds
        /// it the first time Orca confirms the key (`remember`).
        public var botId: String?
        public let setAt: Date
        /// The folder the bot's chats run in (Orca's bots folder, named after the bot).
        public var folder: String?
        /// The bot's folder was given its model (see `set` and `migrate`), so it is not given again.
        var modelGiven: Bool?

        public init(name: String, key: String, botId: String? = nil, setAt: Date, folder: String?) {
            self.name = name
            self.key = key
            self.botId = botId
            self.setAt = setAt
            self.folder = folder
        }
    }

    /// What became of the model of the bot's folder (`FolderModels`).
    public enum ModelOutcome: Equatable, Sendable {
        /// It had no setting of its own and runs on Claude Haiku now.
        case set
        /// It has one, which stays.
        case kept(FolderModel)
        case noFolder
    }

    /// What the bot's chats run on unless the person chose otherwise for its folder.
    public static let model = Delegates.ClaudeModel.haiku
    /// Marks the folder setting made here, so only that one is taken back.
    static let owner = "ops-bot"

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

    /// Names the ops bot, after Orca confirms a bot of that name exists (`key` and `botId` from Orca), and has
    /// its folder run on Claude Haiku unless the folder has a setting of its own.
    @discardableResult
    public func set(
        name: String, key: String, botId: String? = nil, folder: String?, now: Date = Date()
    ) throws -> (setting: Setting, model: ModelOutcome) {
        var setting = Setting(name: name, key: key, botId: botId, setAt: now, folder: folder)
        let model = try giveModel(folder)
        // Another bot was the ops bot: its folder goes back to what it was.
        try FolderModels(env: env).giveBack(owner: Self.owner, keeping: folder)
        setting.modelGiven = true
        try save(File(opsBot: setting))
        return (setting, model)
    }

    /// Keeps the bot's id with a setting that has none, once its key is confirmed. Not when the
    /// ops bot was changed meanwhile.
    public func remember(botId: String, for confirmed: Setting) throws {
        guard var setting = current(), setting.botId == nil, setting.name == confirmed.name, setting.key == confirmed.key else { return }
        setting.botId = botId
        try save(File(opsBot: setting))
    }

    /// Forgets the ops bot and takes back the model `set` gave its folder; a setting the person
    /// made stays. True when there was one to take back.
    @discardableResult
    public func clear() throws -> Bool {
        try save(File(opsBot: nil))
        return try FolderModels(env: env).giveBack(owner: Self.owner)
    }

    /// An ops bot set before folders had models ran on a delegate tier: its folder gets Claude
    /// Haiku, once. A setting the person made stays, and so does whatever they change later.
    /// True when the folder got it now.
    @discardableResult
    public func migrate() throws -> Bool {
        guard var setting = current(), setting.modelGiven != true else { return false }
        let model = try giveModel(setting.folder)
        setting.modelGiven = true
        try save(File(opsBot: setting))
        return model == .set
    }

    private func giveModel(_ folder: String?) throws -> ModelOutcome {
        guard let folder else { return .noFolder }
        return try FolderModels(env: env).give(folder: folder, Self.model, owner: Self.owner).map(ModelOutcome.kept) ?? .set
    }

    /// The exact line the owner runs to give the ops bot the act server.
    public static func addCommand(spillover: String, bot: String) -> String {
        "orca bot tools add \(shellQuote("\(spillover) mcp-server --act --bot \(shellQuote(bot))")) --name \(OpsLimit.server) --bot \(shellQuote(bot))"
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

/// Whether `spillover mcp-server --act` may start (see `OpsBot`). Pure: the answers from
/// Orca come in as closures, so tests give their own. A chat waits 30 seconds for a server and
/// does not try again, so these must be quick.
public enum ActGuard {
    public enum Refusal: Error, Equatable, LocalizedError {
        case noOpsBot
        case noBotGiven
        case notTheOpsBot(given: String, opsBot: String)
        case orcaCannotConfirm(String)
        case otherBot
        case opsBotChanged
        case noChat
        case notLimited
        case otherChatNotLimited(pid: Int32)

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
            case .noChat:
                return "No Claude chat started this server, or Spillover can't see which, so act tools stay off. Start it from the ops bot's tools in Orca."
            case .notLimited:
                return "This chat was started without the ops bot's limit (only Spillover's tools), so act tools stay off. Restart the chat: Spillover's launcher sets the limit when a chat starts in the ops bot's folder."
            case .otherChatNotLimited(let pid):
                return "Another chat in the ops bot's folder (process \(pid)) runs without the ops bot's limit, so act tools stay off. Restart or close that chat, then restart this one."
            }
        }
    }

    /// - Parameters:
    ///   - bot: the `--bot` value the server was started with.
    ///   - setting: the ops bot as set.
    ///   - callingBot: asks Orca for the name of the bot whose chat started this process.
    ///   - idOfBot: asks Orca for the id of the only bot with a name.
    ///   - keyOfBot: asks Orca for the key of a bot by name; slow, so only for a setting without an id.
    ///   - remember: keeps the id with such a setting, its key confirmed.
    ///   - limit: why the chat's limit is not in place (`OpsLimit.problem`), asked last.
    public static func check(
        bot: String?, setting: OpsBot.Setting?, callingBot: () throws -> String, idOfBot: (String) throws -> String,
        keyOfBot: (String) throws -> String, remember: (String, OpsBot.Setting) -> Void = { _, _ in }, limit: () -> Refusal?
    ) -> Refusal? {
        guard let setting else { return .noOpsBot }
        guard let bot, !bot.isEmpty else { return .noBotGiven }
        guard bot == setting.name else { return .notTheOpsBot(given: bot, opsBot: setting.name) }
        do {
            // In any case, as Orca reads names: no two bots have it (`idOfBot`).
            guard try callingBot().lowercased() == setting.name.lowercased() else { return .otherBot }
            let id = try idOfBot(setting.name)
            if let saved = setting.botId {
                guard id == saved else { return .opsBotChanged }
            } else {
                guard try keyOfBot(setting.name) == setting.key else { return .opsBotChanged }
                remember(id, setting)
            }
        } catch { return .orcaCannotConfirm(reason(error)) }
        return limit()
    }

    static func reason(_ error: Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        return McpServer.printable(Redaction.scrub(text), limit: 320)
    }
}
