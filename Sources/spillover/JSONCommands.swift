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
        try print(frontEnd.state())
    }

    func usageJSON(_ args: Args) throws {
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
