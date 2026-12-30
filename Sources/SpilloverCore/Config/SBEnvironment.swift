import Foundation

/// The ONE place in the codebase that reads the process environment and resolves well-known
/// locations (the config module). Everything else receives an `SBEnvironment` by value, which is
/// what makes every other module testable against temp directories.
/// Enforcement: ArchitectureTests.testOnlyConfigReadsProcessEnvironment.
public struct SBEnvironment: Sendable {
    /// The user's home directory (`$HOME`).
    public var home: URL
    /// Spillover's own state root. Default `~/.spillover`, override with `SPILLOVER_HOME`.
    public var appRoot: URL
    /// `~/Library/Application Support` (VS Code family user dirs live below it).
    public var appSupport: URL
    /// Snapshot of the process environment, used as the base when building a launch environment.
    public var processEnv: [String: String]
    /// macOS volumes are case-insensitive by default; path comparison follows this flag.
    public var caseInsensitivePaths: Bool
    /// Folders where plugins and tools run short background Claude jobs (empty unless live).
    public var temporaryFolders: [String] = []

    public init(
        home: URL,
        appRoot: URL? = nil,
        appSupport: URL? = nil,
        processEnv: [String: String] = [:],
        caseInsensitivePaths: Bool = true
    ) {
        self.home = home
        self.appRoot = appRoot ?? home.appendingPathComponent(".spillover", isDirectory: true)
        self.appSupport = appSupport
            ?? home.appendingPathComponent("Library/Application Support", isDirectory: true)
        self.processEnv = processEnv
        self.caseInsensitivePaths = caseInsensitivePaths
    }

    /// `$XDG_CONFIG_HOME` when it is an absolute path, else `~/.config` (the XDG rule).
    static func linuxConfigHome(env: [String: String], home: URL) -> URL {
        if let xdg = env["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
            return URL(fileURLWithPath: xdg, isDirectory: true)
        }
        return home.appendingPathComponent(".config", isDirectory: true)
    }

    /// Build the environment from the real process. Only called from executables' entry points.
    public static func live() -> SBEnvironment {
        let env = ProcessInfo.processInfo.environment
        let home = URL(fileURLWithPath: env["HOME"] ?? NSHomeDirectory(), isDirectory: true)
        var root: URL?
        if let override = env["SPILLOVER_HOME"], override.hasPrefix("/") {
            root = URL(fileURLWithPath: override, isDirectory: true)
        }
        // Case sensitivity follows the volume that holds the home folder (APFS can be either).
        let values = try? home.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        #if os(Linux)
        // Foundation on Linux does not report this; Linux file systems are case-sensitive.
        let caseSensitive = values?.volumeSupportsCaseSensitiveNames ?? true
        // Editors keep their settings under the XDG config folder (~/.config/Code/User, ...).
        let appSupport = linuxConfigHome(env: env, home: home)
        #else
        let caseSensitive = values?.volumeSupportsCaseSensitiveNames ?? false
        let appSupport: URL? = nil
        #endif
        var live = SBEnvironment(
            home: home, appRoot: root, appSupport: appSupport, processEnv: env,
            caseInsensitivePaths: !caseSensitive)
        live.temporaryFolders = ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/", NSTemporaryDirectory()]
        return live
    }

    /// A test run, or a Spillover a test started (it sets `SPILLOVER_TEST_RUN`). It never gets to
    /// the login's services, the gateway's real port or processes it did not start (`TestRunGuard`).
    static let isTestRun: Bool = {
        if ProcessInfo.processInfo.environment["SPILLOVER_TEST_RUN"] == "1" { return true }
        #if os(Linux)
        // XCTest's own class is loaded in a test run only, whatever the runner is called.
        return _typeByName("6XCTest0A4CaseC") != nil
        #else
        return NSClassFromString("XCTestCase") != nil
        #endif
    }()

    /// The home folder and Spillover root of the person logged in, not ones set for a test or a
    /// second copy: what belongs to the login (a user service) is only touched from here.
    var isTheLoginsOwn: Bool {
        guard let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir else { return false }
        let own = URL(fileURLWithPath: String(cString: dir), isDirectory: true).standardizedFileURL.path
        return home.standardizedFileURL.path == own
            && appRoot.standardizedFileURL.path == home.appendingPathComponent(".spillover", isDirectory: true).standardizedFileURL.path
    }

    public var paths: SBPaths { SBPaths(env: self) }
}

/// Every location Spillover reads or writes, derived from one root. Nothing else builds these paths.
public struct SBPaths: Sendable {
    let env: SBEnvironment

    public var root: URL { env.appRoot }
    public var profilesFile: URL { root.appendingPathComponent("profiles.json") }
    public var routesFile: URL { root.appendingPathComponent("routes.json") }
    /// The accounts chosen for Auto, by folder (`RouteStore`).
    public var chosenAccountsFile: URL { root.appendingPathComponent(Self.chosenAccountsName) }
    static let chosenAccountsName = "auto-accounts.json"
    /// Where isolated Claude config dirs are created by default.
    public var profilesDir: URL { root.appendingPathComponent("profiles", isDirectory: true) }
    public var binDir: URL { root.appendingPathComponent("bin", isDirectory: true) }
    /// The launcher binary VS Code (and the shell shim) execs.
    public var launcher: URL { binDir.appendingPathComponent("spillover-launch") }
    public var shimsDir: URL { root.appendingPathComponent("shims", isDirectory: true) }
    public var logsDir: URL { root.appendingPathComponent("logs", isDirectory: true) }
    public var launchLog: URL { logsDir.appendingPathComponent("launch.log") }
    public var backupsDir: URL { root.appendingPathComponent("backups", isDirectory: true) }
    public var installManifest: URL { root.appendingPathComponent("install-manifest.json") }
    public var usageDir: URL { root.appendingPathComponent("usage", isDirectory: true) }
    public var autoPolicyFile: URL { root.appendingPathComponent("auto.json") }
    public var autoChoicesFile: URL { root.appendingPathComponent("auto-choices.json") }
    public var tmpDir: URL { root.appendingPathComponent("tmp", isDirectory: true) }

    /// The default Claude Code config dir (`~/.claude`). It is the "Default" profile.
    public var defaultClaudeDir: URL { env.home.appendingPathComponent(".claude", isDirectory: true) }
}
