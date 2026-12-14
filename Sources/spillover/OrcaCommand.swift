import Foundation
import SpilloverCore

extension Commands {
    /// `spillover orca status|on|off [--force] [--json]` (see `OrcaCommand`): exits with its code.
    func orca(_ args: Args) throws {
        let code: Int32
        do {
            code = try OrcaCommand.run(
                args.positional(1), force: args.flag("force"), json: args.flag("json"), setup: OrcaSetup(env: env),
                home: env.home.path, line: { Out.line($0) })
        } catch let error as OrcaCommand.UsageError {
            throw CLIError.usage(error.text)
        }
        if code != 0 { exit(code) }
    }
}
