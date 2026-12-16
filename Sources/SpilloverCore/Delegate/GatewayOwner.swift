import Foundation

/// Whose gateway a process is. The port and the login are shared by every home on a machine (a
/// second copy, a test run), so neither says anything about the owner. What does is the process's
/// own argument list, read from the kernel: the gateway is always started with
/// `--config <delegate folder>/litellm.yaml`, its launcher always as
/// `<delegate folder>/gateway_launcher.py`. A process is this home's when it runs as this user and
/// that folder is the very folder this home uses (same device and inode, so links and spelling do
/// not matter). The LiteLLM program's own path proves nothing: two homes can share one virtualenv.
/// Whatever cannot be read or does not fit is nobody's, and is left alone.
enum GatewayOwner: Equatable {
    /// This home's, and which run of the process (pids are used again).
    case ours(start: String)
    /// Another Spillover folder's gateway.
    case otherHome(folder: String)
    /// A program that is no gateway of Spillover's.
    case otherProgram
    /// It runs, but what it is cannot be read.
    case unreadable
    case gone

    enum Part: Equatable { case launcher, gateway }

    /// The delegate folder a command line belongs to, and which part it is; nil when it is neither.
    static func folder(argv: [String]) -> (part: Part, folder: String)? {
        guard let program = argv.first.map(name) else { return nil }
        var rest = argv[...]
        if program != "litellm" {
            guard program.lowercased().hasPrefix("python") else { return nil }
            // Python's own switches; after -c or -m the script is another one.
            rest = argv.dropFirst().drop { $0.hasPrefix("-") && $0 != "-c" && $0 != "-m" }
        }
        guard let script = rest.first else { return nil }
        if name(script) == GatewayLauncher.fileName { return parent(script).map { (.launcher, $0) } }
        guard name(script) == "litellm", let flag = rest.firstIndex(of: "--config"), rest.index(after: flag) < rest.endIndex
        else { return nil }
        let config = rest[rest.index(after: flag)]
        guard name(config) == "litellm.yaml" else { return nil }
        return parent(config).map { (.gateway, $0) }
    }

    /// Who `facts` belong to, for the home whose delegate folder is `own`.
    static func of(_ facts: ProcessFacts?, own: String, part: Part? = nil, user: uid_t = getuid()) -> GatewayOwner {
        guard let facts else { return .gone }
        guard let argv = facts.argv else { return .unreadable }
        guard let found = folder(argv: argv) else { return .otherProgram }
        guard facts.uid == user, sameFolder(found.folder, own) else { return .otherHome(folder: found.folder) }
        guard part == nil || part == found.part else { return .otherProgram }
        return .ours(start: facts.start)
    }

    static func sameFolder(_ a: String, _ b: String) -> Bool {
        var x = stat(), y = stat()
        return stat(a, &x) == 0 && stat(b, &y) == 0 && x.st_dev == y.st_dev && x.st_ino == y.st_ino
    }

    private static func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    /// Relative paths depend on a working folder that may have changed, so they prove nothing.
    private static func parent(_ path: String) -> String? {
        path.hasPrefix("/") ? (path as NSString).deletingLastPathComponent : nil
    }
}

/// What the kernel says about a process.
struct ProcessFacts: Equatable, Sendable {
    /// Differs between two processes that had the same pid.
    var start: String
    var uid: uid_t
    /// With its own name first; nil when it cannot be read (also once it has ended).
    var argv: [String]?
}

/// The parts of the machine the gateway's lifecycle needs besides commands: the process table, the
/// port and signals. A command runner that is one as well (the tests' fake) stands in for all of it.
protocol GatewayHost: Sendable {
    /// Nil when there is no such process.
    func facts(_ pid: Int32) -> ProcessFacts?
    /// The processes that listen on `port`, as far as this user may see; nil when it can't be told.
    func listeners(port: Int) -> [Int32]?
    func signal(_ pid: Int32, force: Bool)
}

struct SystemGatewayHost: GatewayHost {
    let runner: CommandRunning
    let lsof: String?

    func facts(_ pid: Int32) -> ProcessFacts? { SessionScanner.facts(of: pid) }

    func listeners(port: Int) -> [Int32]? {
        guard let lsof else { return nil }
        // It exits with 1 when nothing listens.
        let r = runner.run(lsof, ["-t", "-nP", "-iTCP:\(port)", "-sTCP:LISTEN"], env: nil, timeout: 10)
        guard !r.timedOut, r.status == 0 || r.status == 1 else { return nil }
        return r.stdout.split(whereSeparator: \.isNewline).compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
    }

    func signal(_ pid: Int32, force: Bool) { SessionControl.stopHelper(pid, force: force) }
}
