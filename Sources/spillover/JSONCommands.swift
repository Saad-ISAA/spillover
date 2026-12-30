import Foundation
import SpilloverCore

/// Machine-readable commands for desktop front ends (documented in docs/state-json.md), plus the
/// small settings commands their buttons call. The reports, defaults and argument checks live in
/// the core (FrontEndCommands); these only print what it returns.
extension Commands {
    private var frontEnd: FrontEndCommands { FrontEndCommands(service: service) }

    private func print<T: Encodable>(_ value: T) throws {
        Swift.print(String(decoding: try FrontEndCommands.encode(value), as: UTF8.self))
    }

    func state(_ args: Args) throws {
        try print(frontEnd.state(also: Array(args.positionals.dropFirst())))
    }

    func usageJSON(_ args: Args) throws {
        if args.flag("refresh") {
            return try print(frontEnd.refreshLimits(profileId: args.option("profile"), by: try Commands.refreshSource(args)))
        }
        if args.flag("follow") { return try print(frontEnd.followLimits()) }
        try print(frontEnd.usage(days: FrontEndCommands.days(args.option("days")), profileId: args.option("profile")))
    }

    func doctorJSON(_ args: Args) throws {
        try print(frontEnd.health(includeKeychain: !args.flag("no-keychain")))
    }

    func logins(_ args: Args) throws {
        try print(frontEnd.logins(profileId: args.positional(2)))
    }

    func sharing(_ args: Args) throws {
        try print(frontEnd.sharing(profileId: args.positional(2)))
    }

    /// Chat moves and resuming after limits: `chats move <pid> [--auto]`, `chats check`,
    /// `chats prepare <conversation-id>`, `chats resume <conversation-id>`,
    /// `chats continue <conversation-id> [--moved]`.
    func chats(_ args: Args) async throws {
        let rest = Array(args.positionals.dropFirst(2))
        switch args.positional(1) {
        case "move":
            let flags = (args.flag("auto") ? ["--auto"] : []) + (args.flag("confirmed") ? ["--confirmed"] : [])
            try print(await frontEnd.moveChat(rest + flags))
        case "check": try print(frontEnd.resumeCheck())
        case "prepare": try print(frontEnd.prepareResume(rest))
        case "resume": try print(await frontEnd.resumeInHerdr(rest))
        case "continue": try print(await frontEnd.continueInHerdr(rest + (args.flag("moved") ? ["--moved"] : [])))
        default: throw FrontEndCommands.UsageError("usage: spillover chats move <pid> [--auto] [--confirmed] | check | prepare <conversation-id> | resume <conversation-id> | continue <conversation-id> [--moved] --json")
        }
    }

    func routeListJSON() throws {
        try print(frontEnd.routeList())
    }

    func whichJSON(folder: String) throws {
        try print(frontEnd.which(folder: folder))
    }

    /// Auto and per-account settings: what unassigned folders use, the Auto threshold and order,
    /// moving and resuming chats, and the caps past which an account is not used.
    func policy(_ args: Args) throws {
        let arguments = Array(args.positionals.dropFirst())
        let policy = try frontEnd.policy(arguments)
        if (arguments.first ?? "show") == "show" { try print(policy) } else { Out.line("Saved.") }
    }
}
