import Foundation
import SpilloverCore

// spillover-launch: runs in place of the Claude binary.
//
// - Editors run it via `claudeCode.claudeProcessWrapper` with Claude's own arguments.
// - Shells run it through the `claude` symlink in the shims directory (argv[0] == "claude").
//
// It decides which profile the current folder belongs to, then replaces itself with the real
// Claude process (execve), so stdin/stdout/stderr and signals belong to Claude directly.
//
// `spillover-launch --account-shell <id> [folder]` replaces itself with a login shell on that
// account instead (front ends open it in a terminal window).
// Arguments and every environment entry Spillover does not change are passed on as the original
// bytes, so values that are not valid UTF-8 survive untouched.

let env = SBEnvironment.live()
let invokedAs = (CommandLine.arguments.first.map { ($0 as NSString).lastPathComponent }) ?? ""
let mode: LaunchMode = invokedAs == "claude" ? .shellShim : .editorWrapper
let args = Array(CommandLine.arguments.dropFirst())
let cwd = FileManager.default.currentDirectoryPath

/// The environment for the new process: every entry kept as its original bytes, except the keys
/// `planned` sets, changes or removes.
func environment(_ planned: [String: String]) -> [UnsafeMutablePointer<CChar>?] {
    var changed = Set<String>()
    for (k, v) in planned where env.processEnv[k] != v { changed.insert(k) }
    for k in env.processEnv.keys where planned[k] == nil { changed.insert(k) }

    var cEnv: [UnsafeMutablePointer<CChar>?] = []
    var entry = environ
    while let pointer = entry.pointee {
        let raw = String(cString: pointer)
        let key = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? raw
        if !changed.contains(key) { cEnv.append(pointer) }
        entry += 1
    }
    for key in changed.sorted() {
        if let value = planned[key] { cEnv.append(strdup("\(key)=\(value)")) }
    }
    cEnv.append(nil)
    return cEnv
}

func fail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

if args.first == AccountShell.flag {
    let plan: AccountShell.Plan
    do {
        plan = try AccountShell(env: env).plan(Array(args.dropFirst()))
    } catch let failure as AccountShell.Failure {
        fail("spillover: \(failure)", failure == .usage ? 64 : 78)  // EX_USAGE, EX_CONFIG
    } catch {
        fail("spillover: \(error.localizedDescription)", 78)
    }
    guard FileManager.default.changeCurrentDirectoryPath(plan.directory) else {
        fail("spillover: cannot open \(plan.directory)", 78)
    }
    var cEnv = environment(plan.environment)
    var cArgs: [UnsafeMutablePointer<CChar>?] = [strdup(plan.executable)] + plan.arguments.map { strdup($0) } + [nil]
    execve(plan.executable, &cArgs, &cEnv)
    fail("spillover: could not start \(plan.executable): \(String(cString: strerror(errno)))", 126)
}

let request = LaunchRequest(
    mode: mode, cwd: cwd, args: args, environment: env.processEnv,
    parentExecutable: SessionScanner.executable(of: getppid()))

switch LaunchPlanner(env: env).plan(request) {
case .refuse(let message):
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(78)  // EX_CONFIG
case .exec(let plan, _):
    var cEnv = environment(plan.environment)

    var cArgs: [UnsafeMutablePointer<CChar>?] = [strdup(plan.executable)]
    // argv[first + i] is plan.args[i] (an editor's Claude binary, when named first, is skipped);
    // the extra arguments go in at plan.extraArgsIndex.
    let argc = Int(CommandLine.argc)
    let first = min(1 + plan.skippedLeadingArgs, argc)
    let insertAt = min(max(plan.extraArgsIndex, 0), argc - first) + first
    for i in first..<argc {
        if i == insertAt { for extra in plan.extraArgs { cArgs.append(strdup(extra)) } }
        cArgs.append(CommandLine.unsafeArgv[i])
    }
    if insertAt == argc { for extra in plan.extraArgs { cArgs.append(strdup(extra)) } }
    cArgs.append(nil)

    execve(plan.executable, &cArgs, &cEnv)

    // Only reached when execve failed.
    let reason = String(cString: strerror(errno))
    FileHandle.standardError.write(
        Data("spillover: could not start \(plan.executable): \(reason)\n".utf8))
    exit(126)
}
