import Foundation
import XCTest

@testable import SpilloverCore

final class LaunchPlannerTests: XCTestCase {
    private func setup() throws -> (Sandbox, SBEnvironment, URL) {
        let box = try Sandbox()
        let claude = try box.fakeExecutable("tools/claude")
        var env = box.env
        env.processEnv = ["SPILLOVER_REAL_CLAUDE": claude.path, "PATH": "/usr/bin"]
        return (box, env, claude)
    }

    func testUnroutedLeavesEnvironmentUntouched() throws {
        let (box, env, claude) = try setup()
        var base = env.processEnv
        base["CLAUDE_CONFIG_DIR"] = "/user/chosen"
        let decision = LaunchPlanner(env: env).plan(
            LaunchRequest(mode: .editorWrapper, cwd: box.home.path, args: ["--x"], environment: base))
        guard case .exec(let plan, let resolution) = decision else { return XCTFail("\(decision)") }
        XCTAssertEqual(resolution, .unrouted)
        XCTAssertEqual(plan.executable, claude.path)
        XCTAssertEqual(plan.args, ["--x"])
        XCTAssertEqual(plan.environment, base)
    }

    func testRoutedSetsProfileDirectory() throws {
        let (box, env, _) = try setup()
        let service = AppService(env: env)
        let work = try service.profiles.create(displayName: "work")
        let project = try box.mkdir("p")
        try service.assign(folder: project.path, to: work.id)
        let decision = LaunchPlanner(env: env).plan(
            LaunchRequest(mode: .shellShim, cwd: project.path, args: [], environment: env.processEnv))
        guard case .exec(let plan, _) = decision else { return XCTFail("\(decision)") }
        XCTAssertEqual(plan.environment["CLAUDE_CONFIG_DIR"], work.configDir)
        XCTAssertEqual(plan.environment["SPILLOVER_PROFILE"], work.id)
    }

    func testSharedMcpServersReachChatsThroughTheLauncher() throws {
        let (box, env, _) = try setup()
        let service = AppService(env: env)
        let work = try service.profiles.create(displayName: "work")
        let project = try box.mkdir("p")
        try service.assign(folder: project.path, to: work.id)
        let request = { (args: [String]) in
            LaunchRequest(mode: .editorWrapper, cwd: project.path, args: args, environment: env.processEnv)
        }
        func extras(_ args: [String]) -> [String] {
            if case .exec(let plan, _) = LaunchPlanner(env: env).plan(request(args)) { return plan.extraArgs }
            return ["refused"]
        }
        // Not shared yet: nothing added.
        XCTAssertEqual(extras(["--output-format", "stream-json"]), [])

        // Sharing links the name to the normal login's state file (the entries are not read).
        try box.write(".claude.json", #"{"mcpServers": {"tools": {"command": "x"}}}"#)
        let sharing = ProfileSharing(env: env)
        XCTAssertTrue(sharing.canShare(ProfileSharing.mcpServers, from: .builtInDefault()))
        try sharing.share(ProfileSharing.mcpServers, from: .builtInDefault(), to: work)
        let link = URL(fileURLWithPath: work.configDir!).appendingPathComponent(ProfileSharing.mcpServers)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: link.path), box.home.appendingPathComponent(".claude.json").path)

        // Chats get it as one token after Claude's own arguments, which are left as they were.
        let binary = try box.fakeExecutable(".vscode/extensions/anthropic.claude-code-2.1.314-darwin-arm64/resources/native-binary/claude").path
        let options = ["--output-format", "stream-json", "--resume=abc"]
        guard case .exec(let plan, _) = LaunchPlanner(env: env).plan(request([binary] + options)) else { return XCTFail() }
        XCTAssertEqual(plan.extraArgs, ["--mcp-config=\(link.path)"])
        XCTAssertEqual(plan.fullArgs, options + ["--mcp-config=\(link.path)"])
        // A `--` keeps everything after it as text, so the flag goes in front of it.
        guard case .exec(let print, _) = LaunchPlanner(env: env).plan(request(["-p", "--", "--hi"])) else { return XCTFail() }
        XCTAssertEqual(print.fullArgs, ["-p", "--mcp-config=\(link.path)", "--", "--hi"])
        // Commands and launches that choose their own MCP configuration do not.
        XCTAssertEqual(extras(["auth", "status", "--json"]), [])
        XCTAssertEqual(extras([binary, "auth", "status", "--json"]), [])
        XCTAssertEqual(extras([binary, "edit-chrome-settings", "--json"]), [])
        XCTAssertEqual(extras(["--strict-mcp-config", "--mcp-config", "/x.json"]), [])
        // The normal login itself never gets the flag.
        XCTAssertNil(sharing.sharedMcpConfig(for: .builtInDefault()))
    }

    func testABotsOwnToolsFromOrcaKeepSpilloversServersToo() throws {
        // Orca gives a bot its own tools as one more `--mcp-config=<file>` and puts the bot's
        // token in the environment. Claude merges every config it is given, so the bot keeps
        // Orca's file and its token, and still gets the servers Spillover shares.
        let (box, env, _) = try setup()
        let service = AppService(env: env)
        let work = try service.profiles.create(displayName: "work")
        let project = try box.mkdir("bot")
        try service.assign(folder: project.path, to: work.id)
        try box.write(".claude.json", #"{"mcpServers": {"tools": {"command": "x"}}}"#)
        try ProfileSharing(env: env).share(ProfileSharing.mcpServers, from: .builtInDefault(), to: work)
        let link = URL(fileURLWithPath: work.configDir!).appendingPathComponent(ProfileSharing.mcpServers)

        let orcaFile = box.root.appendingPathComponent("orca-launch/mcp.json").path
        var environment = env.processEnv
        environment["ORCA_BOT_TOOLS_TOKEN"] = "test-token"
        let args = ["--add-dir=/tmp/linked", "--mcp-config=\(orcaFile)", "--permission-mode", "default"]
        let request = LaunchRequest(mode: .shellShim, cwd: project.path, args: args, environment: environment)
        guard case .exec(let plan, _) = LaunchPlanner(env: env).plan(request) else { return XCTFail() }
        XCTAssertEqual(plan.args, args)
        XCTAssertEqual(plan.extraArgs, ["--mcp-config=\(link.path)"])
        XCTAssertEqual(plan.fullArgs.filter { $0.hasPrefix("--mcp-config") }, ["--mcp-config=\(orcaFile)", "--mcp-config=\(link.path)"])
        XCTAssertEqual(plan.environment["ORCA_BOT_TOOLS_TOKEN"], "test-token")

        // The space-separated form is kept the same way.
        let spaced = ["--mcp-config", orcaFile, "-p", "hi"]
        guard case .exec(let other, _) = LaunchPlanner(env: env).plan(
            LaunchRequest(mode: .shellShim, cwd: project.path, args: spaced, environment: environment))
        else { return XCTFail() }
        XCTAssertEqual(other.args, spaced)
        XCTAssertEqual(other.extraArgs, ["--mcp-config=\(link.path)"])
        // Only a launch that asks for its own servers alone keeps Spillover's out.
        guard case .exec(let strict, _) = LaunchPlanner(env: env).plan(
            LaunchRequest(mode: .shellShim, cwd: project.path, args: ["--strict-mcp-config"] + args, environment: environment))
        else { return XCTFail() }
        XCTAssertEqual(strict.extraArgs, [])
    }

    func testTheEditorsClaudeBinaryIsRunNotPassedOn() throws {
        // Editors call the wrapper as `<launcher> <their Claude> <arguments>`. Passed on, the
        // binary's path read as a prompt and broke commands: `claude <path> edit-chrome-settings
        // --json` failed with "unknown option '--json'".
        let (box, env, located) = try setup()
        let bundled = try box.fakeExecutable(".vscode/extensions/anthropic.claude-code-2.1.314-darwin-arm64/resources/native-binary/claude").path
        func plan(_ args: [String], mode: LaunchMode = .editorWrapper) -> LaunchPlan? {
            if case .exec(let p, _) = LaunchPlanner(env: env).plan(
                LaunchRequest(mode: mode, cwd: box.home.path, args: args, environment: env.processEnv))
            {
                return p
            }
            return nil
        }
        let command = try XCTUnwrap(plan([bundled, "edit-chrome-settings", "--enabled-by-default", "true", "--json"]))
        XCTAssertEqual(command.executable, bundled)  // exactly the version the extension expects
        XCTAssertEqual(command.args, ["edit-chrome-settings", "--enabled-by-default", "true", "--json"])
        XCTAssertEqual(command.skippedLeadingArgs, 1)

        let chat = try XCTUnwrap(plan([bundled, "--output-format", "stream-json"]))
        XCTAssertEqual(chat.executable, bundled)
        XCTAssertEqual(chat.fullArgs, ["--output-format", "stream-json"])

        // Without a binary named first, or with one that cannot run, Claude is found as before
        // and every argument is passed on.
        let plain = try XCTUnwrap(plan(["--output-format", "stream-json"]))
        XCTAssertEqual(plain.executable, located.path)
        XCTAssertEqual(plain.skippedLeadingArgs, 0)
        let missing = try XCTUnwrap(plan(["/Users/example/gone/claude", "--x"]))
        XCTAssertEqual(missing.executable, located.path)
        XCTAssertEqual(missing.args, ["/Users/example/gone/claude", "--x"])
        // Spillover's own launcher is never run in its place (that would loop).
        let ours = try XCTUnwrap(plan([env.paths.launcher.path, "--x"]))
        XCTAssertNotEqual(ours.executable, env.paths.launcher.path)
        // In a terminal the first word can be a prompt, so it is always passed on.
        let shell = try XCTUnwrap(plan([bundled, "--x"], mode: .shellShim))
        XCTAssertEqual(shell.args, [bundled, "--x"])
    }

    func testRoutedToDefaultUnsetsDirectory() throws {
        let (box, env, _) = try setup()
        let project = try box.mkdir("p")
        try AppService(env: env).assign(folder: project.path, to: Profile.defaultID)
        var base = env.processEnv
        base["CLAUDE_CONFIG_DIR"] = "/from/extension/setting"
        let decision = LaunchPlanner(env: env).plan(
            LaunchRequest(mode: .editorWrapper, cwd: project.path, args: [], environment: base))
        guard case .exec(let plan, _) = decision else { return XCTFail("\(decision)") }
        XCTAssertNil(plan.environment["CLAUDE_CONFIG_DIR"])
    }

    func testRefusalNeverFallsBackToAnotherAccount() throws {
        let (box, env, _) = try setup()
        let project = try box.mkdir("p")
        try RouteStore(env: env).set(folder: project.path, profileId: "ghost", knownProfileIDs: ["ghost"])
        let decision = LaunchPlanner(env: env).plan(
            LaunchRequest(mode: .editorWrapper, cwd: project.path, args: [], environment: env.processEnv))
        guard case .refuse(let message) = decision else { return XCTFail("expected refusal") }
        XCTAssertTrue(message.contains("ghost"))
    }

    func testBypassSkipsRouting() throws {
        let (box, env, _) = try setup()
        let project = try box.mkdir("p")
        try RouteStore(env: env).set(folder: project.path, profileId: "ghost", knownProfileIDs: ["ghost"])
        var base = env.processEnv
        base["SPILLOVER_BYPASS"] = "1"
        let decision = LaunchPlanner(env: env).plan(
            LaunchRequest(mode: .editorWrapper, cwd: project.path, args: [], environment: base))
        guard case .exec(_, let resolution) = decision else { return XCTFail("\(decision)") }
        XCTAssertEqual(resolution, .unrouted)
    }

    func testLaunchLogHasNoArguments() throws {
        let (box, env, _) = try setup()
        _ = LaunchPlanner(env: env).plan(
            LaunchRequest(
                mode: .editorWrapper, cwd: box.home.path, args: ["--secret-prompt", "do the thing"],
                environment: env.processEnv))
        let log = box.read(env.paths.launchLog)
        XCTAssertTrue(log.contains("result=unrouted"))
        XCTAssertFalse(log.contains("secret-prompt"))
        XCTAssertEqual(SafeFS.permissions(of: env.paths.launchLog), 0o600)
    }

    func testLaunchLogKeepsLongFolderNamesAndCannotBeForged() throws {
        let (box, env, _) = try setup()
        let folder = try box.mkdir("a-very-long-hyphenated-project-folder-name-for-a-client")
        _ = LaunchPlanner(env: env).plan(
            LaunchRequest(mode: .shellShim, cwd: folder.path, args: [], environment: env.processEnv))
        LaunchLog(env: env).append(mode: .shellShim, cwd: "/x\nfake line", profile: "-", outcome: "unrouted")
        let log = box.read(env.paths.launchLog)
        XCTAssertTrue(log.contains("a-very-long-hyphenated-project-folder-name-for-a-client"))
        XCTAssertEqual(log.split(separator: "\n").count, 2)
    }

    func testMissingClaudeRefuses() throws {
        let box = try Sandbox()
        var env = box.env
        env.processEnv = ["PATH": box.home.path + "/empty"]
        let decision = LaunchPlanner(env: env).plan(
            LaunchRequest(mode: .shellShim, cwd: box.home.path, args: [], environment: env.processEnv))
        guard case .refuse = decision else { return XCTFail("expected refusal") }
    }
}

final class RealClaudeLocatorTests: XCTestCase {
    func testVersionParsingAndOrdering() {
        XCTAssertEqual(RealClaudeLocator.parseVersion("anthropic.claude-code-2.1.310-darwin-arm64"), [2, 1, 310])
        XCTAssertTrue(RealClaudeLocator.isNewer([2, 1, 310], than: [2, 1, 99]))
        XCTAssertFalse(RealClaudeLocator.isNewer([2, 1], than: [2, 1, 0]))
    }

    func testEditorModePrefersNewestBundledBinary() throws {
        let box = try Sandbox()
        try box.fakeExecutable(".vscode/extensions/anthropic.claude-code-2.1.9-darwin-arm64/resources/native-binary/claude")
        let newest = try box.fakeExecutable(
            ".vscode/extensions/anthropic.claude-code-2.1.10-darwin-arm64/resources/native-binary/claude")
        let onPath = try box.fakeExecutable("bin/claude")
        let locator = RealClaudeLocator(env: box.env)
        let base = ["PATH": onPath.deletingLastPathComponent().path]
        XCTAssertEqual(locator.locate(mode: .editorWrapper, baseEnv: base), newest.path)
        XCTAssertEqual(locator.locate(mode: .shellShim, baseEnv: base), onPath.path)
    }

    func testNeverReturnsOwnShim() throws {
        let box = try Sandbox()
        let launcher = try box.fakeExecutable("build/spillover-launch")
        try ShellShim(env: box.env).installLauncher(from: launcher)
        let real = try box.fakeExecutable("bin/claude")
        let base = ["PATH": "\(box.env.paths.shimsDir.path):\(real.deletingLastPathComponent().path)"]
        XCTAssertEqual(RealClaudeLocator(env: box.env).locate(mode: .shellShim, baseEnv: base), real.path)
    }
}

final class ShellTests: XCTestCase {
    func testRCBlockInstallIsIdempotentAndReversible() throws {
        let box = try Sandbox()
        let rc = try box.write(".zshrc", "export FOO=1\n# keep me\n")
        let shim = ShellShim(env: box.env)
        try RCFile.install(block: shim.rcBlock(), at: rc)
        try RCFile.install(block: shim.rcBlock(), at: rc)
        let text = box.read(rc)
        XCTAssertEqual(text.components(separatedBy: ShellShim.beginMarker).count, 2)
        XCTAssertTrue(text.contains("$HOME/.spillover/shims"))
        try RCFile.uninstall(at: rc)
        XCTAssertEqual(box.read(rc), "export FOO=1\n# keep me\n")
    }

    #if os(Linux)
    func testLinuxShellFilesAreBashrcAndAnExistingZshrc() throws {
        let box = try Sandbox()
        let shim = ShellShim(env: box.env)
        XCTAssertEqual(shim.defaultRCFiles().map(\.lastPathComponent), [".bashrc"])
        try box.write(".zshrc", "# mine\n")
        XCTAssertEqual(shim.defaultRCFiles().map(\.lastPathComponent), [".bashrc", ".zshrc"])

        let steps = Setup(env: box.env).connectShell()
        XCTAssertEqual(steps.map(\.ok), [true, true])
        XCTAssertTrue(RCFile.hasBlock(at: box.home.appendingPathComponent(".bashrc")))
        XCTAssertTrue(box.read(box.home.appendingPathComponent(".zshrc")).hasPrefix("# mine\n"))
        _ = Setup(env: box.env).disconnectShell()
        XCTAssertFalse(RCFile.hasBlock(at: box.home.appendingPathComponent(".bashrc")))
        XCTAssertEqual(box.read(box.home.appendingPathComponent(".zshrc")), "# mine\n")
    }
    #endif

    func testRCInstallIntoMissingFile() throws {
        let box = try Sandbox()
        let rc = box.home.appendingPathComponent(".zshrc")
        try RCFile.install(block: ShellShim(env: box.env).rcBlock(), at: rc)
        XCTAssertTrue(RCFile.hasBlock(at: rc))
        try RCFile.uninstall(at: rc)
        XCTAssertEqual(box.read(rc), "")
    }

    func testShellQuote() {
        XCTAssertEqual(ShellQuote.quote("a b"), "'a b'")
        XCTAssertEqual(ShellQuote.quote("it's"), "'it'\\''s'")
        XCTAssertEqual(ShellQuote.quote("$(rm -rf ~)"), "'$(rm -rf ~)'")
    }

    func testLoginScriptQuotesEverything() throws {
        let box = try Sandbox()
        let launcher = TerminalLauncher(env: box.env, runner: FakeRunner())
        let p = Profile(id: "w", displayName: "W", configDir: "/x/it's here")
        let body = launcher.scriptBody(profile: p, folder: nil, claudePath: "/bin/claude", command: ["auth", "login"])
        XCTAssertTrue(body.contains("export CLAUDE_CONFIG_DIR='/x/it'\\''s here'"))
        XCTAssertTrue(body.contains("'/bin/claude' 'auth' 'login'"))
        let def = launcher.scriptBody(
            profile: .builtInDefault(), folder: "/p", claudePath: "/bin/claude", command: [])
        XCTAssertTrue(def.contains("unset CLAUDE_CONFIG_DIR"))
    }
}
