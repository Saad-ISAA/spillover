import Foundation

/// The ops bot's chats can use Spillover's own tools and nothing else: no shell, files, web,
/// subagents, other MCP servers or anything else Claude offers. The launcher starts every chat in the ops bot's folder
/// with `arguments`, and the act server serves only chats that run with them (`problem`).
///
/// It is an allow-list, so a tool Claude gains later is out too, in two layers:
/// - What the chat is given: no built-in tools (`--tools=`, which also leaves out tools that
///   plugins register), only servers the launch itself names (`--strict-mcp-config`), of those
///   only `spillover-ops` (`allowedMcpServers`; Orca hands a bot its servers after the start, and
///   this covers them), and no Chrome (its server is exempt from both, hence `--no-chrome`).
/// - What a call may do: a hook that refuses every tool whose name is not Spillover's. It holds
///   with `--dangerously-skip-permissions`, against hooks that allow the call, and for a server
///   that a settings file allows as well (Claude adds those lists up).
public enum OpsLimit {
    /// The name the ops bot's act server has in its chats (`OpsBot.addCommand`).
    public static let server = "spillover-ops"

    static let flags = ["--tools=", "--strict-mcp-config", "--no-chrome"]

    /// A shell built-in only, so there is nothing to be missing; exit 2 is a refusal to Claude.
    private static let hook: JSONValue = .object([
        "matcher": .string("^(?!mcp__\(server)__)"),
        "hooks": .array([
            .object([
                "type": .string("command"),
                "command": .string("echo 'The ops bot can use only Spillover tools.' >&2; exit 2"),
            ])
        ]),
    ])
    private static let allowed: JSONValue = .array([.object(["serverName": .string(server)])])

    /// Whether a chat started in `folder` is one of the ops bot's: in its folder or below it.
    public static func applies(to folder: String, env: SBEnvironment) -> Bool {
        let bot = OpsBot(env: env)
        guard let setting = bot.current() else { return false }
        return covers(setting.folder ?? bot.botFolder(setting.name).path, folder, env: env)
    }

    private static func covers(_ botFolder: String, _ folder: String, env: SBEnvironment) -> Bool {
        guard let path = PathNormalizer.normalize(folder, caseInsensitive: env.caseInsensitivePaths, home: env.home.path) else { return false }
        return RouteTable(routes: [Route(folder: botFolder, profileId: "")], caseInsensitive: env.caseInsensitivePaths).match(path) != nil
    }

    /// What the launcher adds. Claude takes only the last `--settings`, so the launch's own (Orca
    /// passes one, as JSON) go into it. Nil when the launch names tools itself: Claude adds every `--tools`
    /// up, so the limit could not hold.
    static func arguments(for args: [String]) -> [String]? {
        guard values(of: "--tools", in: args).isEmpty else { return nil }
        var settings = values(of: "--settings", in: args).last.flatMap(settings) ?? [:]
        settings["allowedMcpServers"] = allowed
        var hooks: [String: JSONValue] = [:]
        if case .object(let own)? = settings["hooks"] { hooks = own }
        var before: [JSONValue] = []
        if case .array(let own)? = hooks["PreToolUse"] { before = own }
        hooks["PreToolUse"] = .array([hook] + before)
        settings["hooks"] = .object(hooks)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(JSONValue.object(settings)) else { return nil }
        return flags + ["--settings=" + String(decoding: data, as: UTF8.self)]
    }

    /// Whether a Claude with these arguments runs with the limit.
    static func holds(_ args: [String]) -> Bool {
        let own = Array(args.prefix { $0 != "--" })
        guard values(of: "--tools", in: own) == [""], own.contains("--strict-mcp-config"),
            own.last(where: { $0 == "--chrome" || $0 == "--no-chrome" }) == "--no-chrome",
            let settings = values(of: "--settings", in: own).last.flatMap(settings), settings["allowedMcpServers"] == allowed,
            case .object(let hooks)? = settings["hooks"], case .array(let before)? = hooks["PreToolUse"]
        else { return false }
        return before.contains(hook)
    }

    /// Every value given for an option, as `--name=value` or `--name value`. An option without one
    /// counts as "": it is there.
    private static func values(of name: String, in args: [String]) -> [String] {
        let own = Array(args.prefix { $0 != "--" })
        return own.indices.compactMap { i in
            if own[i].hasPrefix(name + "=") { return String(own[i].dropFirst(name.count + 1)) }
            guard own[i] == name else { return nil }
            return i + 1 < own.count ? own[i + 1] : ""
        }
    }

    private static func settings(_ value: String) -> [String: JSONValue]? {
        guard case .object(let object)? = try? JSONDecoder().decode(JSONValue.self, from: Data(value.utf8)) else { return nil }
        return object
    }

    /// `--settings` names a file: it is left out, since other users can read a command line and
    /// the file may hold a key.
    static func leavesOutSettings(_ args: [String]) -> Bool {
        values(of: "--settings", in: args).last.map { settings($0) == nil } ?? false
    }

    // MARK: The act server's check

    /// A running Claude: its arguments as the system reports them, which a chat can't change for
    /// itself once it runs.
    struct Chat: Equatable {
        let pid: Int32
        let args: [String]
    }

    /// Why the act server must not serve the chat that started it, or nil. That chat has to be
    /// limited, and so has every other one in the bot's folder: an unlimited one has a shell, and
    /// could start this server from a limited Claude of its own.
    static func problem(startedBy chat: Chat?, inFolder: [Chat]) -> ActGuard.Refusal? {
        guard let chat else { return .noChat }
        guard holds(chat.args) else { return .notLimited }
        return inFolder.first { !holds($0.args) }.map { .otherChatNotLimited(pid: $0.pid) }
    }

    /// The same for this process. A chat that is just being restarted may still be ending, so one
    /// elsewhere in the folder gets a few seconds.
    public static func problem(env: SBEnvironment, wait: TimeInterval = 5) -> ActGuard.Refusal? {
        let bot = OpsBot(env: env)
        guard let setting = bot.current() else { return .noOpsBot }
        let folder = setting.folder ?? bot.botFolder(setting.name).path
        let chat = SessionScanner.claudeAbove(getpid())
        let end = Date().addingTimeInterval(wait)
        while true {
            let inFolder = SessionScanner(env: env).scan().filter { $0.cwd.map { covers(folder, $0, env: env) } ?? false }
                .compactMap { other in SessionScanner.arguments(of: other.pid).map { Chat(pid: other.pid, args: $0) } }
            let problem = problem(startedBy: chat, inFolder: inFolder)
            guard case .otherChatNotLimited? = problem, Date() < end else { return problem }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }
}
