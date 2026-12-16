import Foundation
import SpilloverCore

extension Commands {
    /// `spillover connect …` (see `ConnectCommand`): exits with its code.
    func connect(_ args: Args) async throws {
        var options: [String: String] = [:]
        for key in ["hc", "socket", "data", "profile", "cli"] {
            if let value = args.option(key) { options[key] = value }
        }
        let code: Int32
        do {
            code = try await ConnectCommand.run(
                verb: args.positional(1), target: args.positional(2), options: options, reset: args.flag("reset"),
                check: args.flag("check"), force: args.flag("force"), json: args.flag("json"), tab: args.option("tab") ?? (args.flag("tab") ? "" : nil),
                connections: Connections(env: env), mover: { ChatToOrca(env: env) }, moves: ConnectionMoveStore(env: env),
                home: env.home.path, line: { Out.line($0) })
        } catch let error as ConnectCommand.UsageError {
            throw CLIError.usage(error.text)
        }
        if code != 0 { exit(code) }
    }
}
