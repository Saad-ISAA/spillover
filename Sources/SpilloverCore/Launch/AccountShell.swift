import Foundation

/// "Open a terminal on this account": a login shell whose Claude uses one profile, started in a
/// folder. This decides what to run; `spillover-launch --account-shell <id> [folder]` does the
/// exec, because the launcher is the only program that replaces itself with another.
public struct AccountShell {
    /// The launcher's first argument that selects this mode. Claude has no such option, so an
    /// editor's Claude arguments never collide with it.
    public static let flag = "--account-shell"
    public static let usage = "spillover-launch --account-shell <profile-id> [folder]"

    public struct Plan: Equatable {
        /// The shell, an absolute path.
        public let executable: String
        public let arguments: [String]
        /// The full environment for the shell.
        public let environment: [String: String]
        public let directory: String
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case usage
        case unknownProfile(String)
        case notAFolder(String)

        public var description: String {
            switch self {
            case .usage: return "usage: \(AccountShell.usage)"
            case .unknownProfile(let id): return "No account with id '\(id)'. See `spillover profile list`."
            case .notAFolder(let path): return "Not a folder: \(path)"
            }
        }
    }

    private let env: SBEnvironment

    public init(env: SBEnvironment) {
        self.env = env
    }

    /// `arguments` are the ones after `flag`: the profile id and an optional folder (default: home).
    public func plan(_ arguments: [String]) throws -> Plan {
        guard (1...2).contains(arguments.count), let id = arguments.first, !id.isEmpty else {
            throw Failure.usage
        }
        guard let profile = try ProfileStore(env: env).profile(id: id) else {
            throw Failure.unknownProfile(id)
        }
        let folder = arguments.count > 1 ? arguments[1] : env.home.path
        var isDir: ObjCBool = false
        guard folder.hasPrefix("/"), FileManager.default.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue
        else { throw Failure.notAFolder(folder) }

        let shell = env.processEnv["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/sh"
        var environment = ProfileEnvironment.apply(profile, to: env.processEnv)
        environment["PWD"] = folder
        return Plan(executable: shell, arguments: ["-l"], environment: environment, directory: folder)
    }
}
