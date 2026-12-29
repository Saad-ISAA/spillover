import Foundation
import XCTest

@testable import SpilloverCore

final class DelegatesTests: XCTestCase {
    private let providerKey = "pk-test-0123456789abcdefTOPSECRET"

    /// A sandbox with fake Claude, curl, python3 and lsof. curl answers "up" unless `up` is false.
    private func setup(up: Bool = true, extraEnv: [String: String] = [:]) throws -> (Sandbox, SBEnvironment, FakeRunner, String) {
        let box = try Sandbox()
        let claude = try box.fakeExecutable("tools/claude")
        for t in ["curl", "python3", "lsof"] { try box.fakeExecutable("tools/\(t)") }
        try box.mkdir(".spillover")
        var env = box.env
        env.processEnv = ["PATH": claude.deletingLastPathComponent().path, "SPILLOVER_REAL_CLAUDE": claude.path].merging(extraEnv) { $1 }
        let runner = FakeRunner()
        runner.handler = { exe, _ in
            if exe.hasSuffix("/curl") { return CommandResult(status: up ? 0 : 7) }
            return CommandResult(status: 0)
        }
        runner.gateway(in: Delegates(env: env, runner: runner).folder.path)
        return (box, env, runner, claude.path)
    }

    private func configured(_ d: Delegates) throws {
        try d.addProvider(name: "acme", kind: .openai, baseURL: "https://api.acme.example/v1", models: ["alpha-1", "alpha-2", "auto-pick=auto"])
        try d.setKey("acme", key: providerKey)
    }

    private func markInstalled(_ d: Delegates) throws {
        try FileManager.default.createDirectory(at: d.litellmBinary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: d.litellmBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: d.litellmBinary.path)
        try Data("\(Delegates.litellmVersion)\n".utf8).write(to: d.installStamp)
    }

    // MARK: Configuration and keys

    func testGeneratedConfigHoldsNoKeysAndKeysFileIsOwnerOnly() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)

        let yaml = box.read(d.gatewayConfig)
        XCTAssertFalse(yaml.contains(providerKey))
        XCTAssertTrue(yaml.contains("api_key: os.environ/ACME_API_KEY"))
        XCTAssertTrue(yaml.contains("master_key: os.environ/SPILLOVER_GATEWAY_KEY"))
        XCTAssertTrue(yaml.contains("use_chat_completions_url_for_anthropic_messages: true"))
        XCTAssertTrue(yaml.contains("callbacks: usage_logger.handler"))
        XCTAssertTrue(yaml.contains("model_name: \"auto-pick\""))
        XCTAssertTrue(yaml.contains("model: \"openai/auto\""))
        XCTAssertTrue(yaml.contains("api_base: \"https://api.acme.example/v1\""))
        // The picker's behavesAs ids answer with the default model.
        XCTAssertTrue(yaml.contains("model_name: \"claude-sonnet-5\""))

        XCTAssertEqual(SafeFS.permissions(of: d.keysFile), 0o600)
        XCTAssertTrue(box.read(d.keysFile).contains("ACME_API_KEY=\(providerKey)"))
        for file in [d.providersFile, d.childSettingsFile, d.loggerFile] {
            XCTAssertFalse(box.read(file).isEmpty, file.lastPathComponent)
            XCTAssertFalse(box.read(file).contains(providerKey), file.lastPathComponent)
        }
        XCTAssertTrue(box.read(d.childSettingsFile).contains("claude-sonnet-5"))

        let status = d.providers()
        XCTAssertEqual(status.map(\.hasKey), [true])
        XCTAssertEqual(status.first?.models, ["alpha-1", "alpha-2", "auto-pick"])
        XCTAssertEqual(d.config().defaultModel, "alpha-1")

        // Never in the state JSON.
        let encoder = JSONEncoder()
        let state = String(decoding: try encoder.encode(d.state()), as: UTF8.self)
        XCTAssertFalse(state.contains(providerKey))
        XCTAssertTrue(state.contains("\"hasKey\":true"))
        let report = String(decoding: try encoder.encode(StateReport.build(env: env, sessions: [])), as: UTF8.self)
        XCTAssertFalse(report.contains(providerKey))
        XCTAssertTrue(report.contains("\"delegate\""))
    }

    func testProviderWithoutKeyIsLeftOutOfTheGateway() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try d.addProvider(name: "acme", kind: .openai, baseURL: "https://api.acme.example/v1", models: ["alpha-1"])
        XCTAssertTrue(box.read(d.gatewayConfig).contains("model_list: []"))
        XCTAssertEqual(d.providers().map(\.hasKey), [false])
        XCTAssertThrowsError(try d.setKey("acme", key: "  \n")) { XCTAssertEqual($0 as? Delegates.DelegateError, .emptyKey) }
        XCTAssertThrowsError(try d.setKey("nobody", key: "x")) {
            XCTAssertEqual($0 as? Delegates.DelegateError, .unknownProvider("nobody"))
        }
    }

    func testProviderRules() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        XCTAssertThrowsError(try d.addProvider(name: "bad name", kind: .openai, baseURL: "https://x.example"))
        XCTAssertThrowsError(try d.addProvider(name: "p", kind: .openai, baseURL: "http://x.example"))
        try configured(d)
        XCTAssertThrowsError(try d.addProvider(name: "acme", kind: .openai, baseURL: "https://x.example")) {
            XCTAssertEqual($0 as? Delegates.DelegateError, .exists("acme"))
        }
        XCTAssertThrowsError(try d.addProvider(name: "other", kind: .anthropic, baseURL: "https://x.example", models: ["alpha-1"])) {
            XCTAssertEqual($0 as? Delegates.DelegateError, .duplicateModel("alpha-1"))
        }
        XCTAssertThrowsError(try d.addProvider(name: "other", kind: .openai, baseURL: "https://x.example", models: ["has space"]))
        XCTAssertThrowsError(try d.setDefault("nope")) { XCTAssertEqual($0 as? Delegates.DelegateError, .unknownModel("nope")) }
        XCTAssertThrowsError(try d.setDefault("alpha-1", nightStart: "25:00"))
        try d.setDefault("alpha-2", night: "alpha-1", nightStart: "18:30", nightEnd: "04:00")
        XCTAssertEqual(d.config().defaultModel, "alpha-2")
        XCTAssertEqual(d.config().nightModel, "alpha-1")
        XCTAssertEqual(d.config().nightStart, "18:30")

        try d.setModels("acme", ["alpha-2"])
        XCTAssertNil(d.config().nightModel)
        try d.removeProvider("acme")
        XCTAssertFalse(box.read(d.keysFile).contains(providerKey))
        XCTAssertNil(d.config().defaultModel)
        XCTAssertTrue(Delegates.presets.contains { $0.baseURL == "https://dashscope-intl.aliyuncs.com/compatible-mode/v1" })
    }

    // MARK: Time of day

    func testDefaultModelByTimeOfDayCrossingMidnight() throws {
        var config = Delegates.Config()
        config.providers = [Delegates.Provider(name: "p", kind: .openai, baseURL: "https://x.example", models: ["day", "night"])]
        config.defaultModel = "day"
        config.nightModel = "night"
        let utc = TimeZone(identifier: "UTC")!
        func at(_ hm: String) -> String? {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = utc
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return Delegates.model(at: f.date(from: "2026-12-12 \(hm)")!, config: config, timeZone: utc)
        }
        XCTAssertEqual(at("16:59"), "day")
        XCTAssertEqual(at("17:00"), "night")
        XCTAssertEqual(at("23:59"), "night")
        XCTAssertEqual(at("00:00"), "night")
        XCTAssertEqual(at("02:59"), "night")
        XCTAssertEqual(at("03:00"), "day")
        XCTAssertEqual(at("12:00"), "day")

        config.nightStart = "01:00"
        config.nightEnd = "05:00"
        XCTAssertEqual(at("00:59"), "day")
        XCTAssertEqual(at("01:00"), "night")
        XCTAssertEqual(at("05:00"), "day")

        config.nightEnd = "01:00"
        XCTAssertEqual(at("01:00"), "day", "an empty window is never night")

        config.nightModel = nil
        config.nightStart = "17:00"
        config.nightEnd = "03:00"
        XCTAssertEqual(at("23:00"), "day")
        config.defaultModel = nil
        XCTAssertEqual(at("12:00"), "day", "falls back to the first model")
        XCTAssertNil(Delegates.model(at: Date(), config: Delegates.Config()))

        XCTAssertEqual(Delegates.minutes("03:00"), 180)
        XCTAssertNil(Delegates.minutes("24:00"))
        XCTAssertNil(Delegates.minutes("3:5"))
    }

    func testModelOverrideFromEnvironment() throws {
        let (box, env, runner, _) = try setup(extraEnv: ["SPILLOVER_DELEGATE_MODEL": "alpha-2"])
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        XCTAssertEqual(d.currentModel(), "alpha-2")
    }

    // MARK: CLAUDE.md block

    func testInstructionsBlockIsIdempotentAndRemovalIsByteIdentical() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        let original = "# My rules\n\nKeep answers short.\n"
        let file = try box.write(".claude/CLAUDE.md", original)
        XCTAssertFalse(d.instructionsOn)

        XCTAssertTrue(try d.enableInstructions())
        let on = box.read(file)
        XCTAssertTrue(on.hasPrefix(original))
        XCTAssertTrue(on.contains(Delegates.startMarker) && on.contains(Delegates.endMarker))
        XCTAssertTrue(on.contains("spillover delegate --tier quick \"task\""))
        XCTAssertTrue(d.instructionsOn)
        XCTAssertTrue(d.state().instructions)
        let backups = try FileManager.default.contentsOfDirectory(at: env.paths.backupsDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(backups.first.map(box.read), original)

        XCTAssertFalse(try d.enableInstructions(), "already on: nothing written")
        XCTAssertEqual(box.read(file), on)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: env.paths.backupsDir.path).count, 1)

        // Text added after the block survives removal.
        try Data((on + "\nLater note.\n").utf8).write(to: file)
        XCTAssertTrue(try d.disableInstructions())
        XCTAssertEqual(box.read(file), original + "\nLater note.\n")
        try Data(original.utf8).write(to: file)
        XCTAssertTrue(try d.enableInstructions())
        XCTAssertTrue(try d.disableInstructions())
        XCTAssertEqual(box.read(file), original)
        XCTAssertFalse(try d.disableInstructions())
        XCTAssertFalse(d.instructionsOn)

        // An updated block replaces the old one in place.
        let stale = original + "\n" + Delegates.startMarker + "\nold text\n" + Delegates.endMarker + "\n"
        try Data(stale.utf8).write(to: file)
        XCTAssertTrue(try d.enableInstructions())
        XCTAssertEqual(box.read(file), original + "\n" + Delegates.instructions + "\n")

        try Data((original + Delegates.startMarker + "\n").utf8).write(to: file)
        XCTAssertThrowsError(try d.enableInstructions())
    }

    func testInstructionsOnANewFile() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        XCTAssertTrue(try d.enableInstructions())
        XCTAssertEqual(box.read(d.claudeMd), Delegates.instructions + "\n")
        XCTAssertTrue(try d.disableInstructions())
        XCTAssertEqual(box.read(d.claudeMd), "")
    }

    func testInstructionsNameNoProviders() {
        for word in ["dashscope", "Model Studio", "qwen", "deepseek"] {
            XCTAssertFalse(Delegates.instructions.localizedCaseInsensitiveContains(word), word)
        }
    }

    // MARK: Import

    private let legacyYAML = """
        # An older hand-made gateway.
        model_list:
          - model_name: alpha-1        # main model
            litellm_params: &acme
              model: openai/alpha-1
              api_base: os.environ/ACME_ENDPOINT
              api_key: os.environ/ACME_KEY
          - model_name: alpha-2
            litellm_params: {<<: *acme, model: openai/alpha-2}
          - model_name: qwen-a
            litellm_params: &ms
              model: openai/qwen-a
              api_base: os.environ/MODEL_STUDIO_URL
              api_key: os.environ/MODEL_STUDIO_API_KEY
          - model_name: studio-auto
            litellm_params: {<<: *ms, model: openai/auto}
          - model_name: claude-sonnet-5
            litellm_params: {<<: *acme, model: openai/alpha-1}

        litellm_settings:
          drop_params: true
          use_chat_completions_url_for_anthropic_messages: true

        router_settings:
          num_retries: 2
          fallbacks:
            - alpha-1: [alpha-2, missing-model]
            - qwen-a: [studio-auto]

        general_settings:
          master_key: os.environ/OLD_GATEWAY_KEY
        """

    private let legacyEnv = """
        ACME_ENDPOINT=https://api.acme.example/v1
        export ACME_KEY="acme-secret-value-111111111111"
        MODEL_STUDIO_URL=https://dashscope-intl.aliyuncs.com/compatible-mode/v1
        MODEL_STUDIO_API_KEY=studio-secret-value-22222222222
        OLD_GATEWAY_KEY=old-gateway-secret-3333333333
        """

    func testImportFromAnExistingGatewayFolder() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        try box.write("gateway-src/litellm.yaml", legacyYAML)
        try box.write("gateway-src/.env", legacyEnv, mode: 0o600)
        try box.write(
            "gateway-src/delegate.sh",
            "if [ \"$H\" -ge 22 ]; then DEFAULT_MODEL=\"qwen-a\"; else DEFAULT_MODEL=\"alpha-1\"; fi\n")
        let d = Delegates(env: env, runner: runner)

        let result = try d.importExisting(from: box.home.appendingPathComponent("gateway-src"))
        XCTAssertEqual(result.providers, ["acme", "model-studio"])
        XCTAssertEqual(result.models, 4)
        XCTAssertEqual(result.keys, ["acme", "model-studio"])
        let shown = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        for secret in ["acme-secret", "studio-secret", "old-gateway-secret"] { XCTAssertFalse(shown.contains(secret)) }

        let config = d.config()
        XCTAssertEqual(config.providers.map(\.name), ["acme", "model-studio"])
        XCTAssertEqual(config.providers[0].baseURL, "https://api.acme.example/v1")
        XCTAssertEqual(config.providers[0].models, ["alpha-1", "alpha-2"])
        XCTAssertEqual(config.providers[1].models, ["qwen-a", "studio-auto=auto"])
        XCTAssertEqual(config.providers[1].baseURL, "https://dashscope-intl.aliyuncs.com/compatible-mode/v1")
        XCTAssertEqual(config.fallbacks, ["alpha-1": ["alpha-2"], "qwen-a": ["studio-auto"]])
        XCTAssertEqual(config.defaultModel, "alpha-1")
        XCTAssertEqual(config.nightModel, "qwen-a")

        let keys = box.read(d.keysFile)
        XCTAssertTrue(keys.contains("ACME_API_KEY=acme-secret-value-111111111111"))
        XCTAssertTrue(keys.contains("MODEL_STUDIO_API_KEY=studio-secret-value-22222222222"))
        XCTAssertFalse(keys.contains("old-gateway-secret"), "the gateway makes its own key")
        XCTAssertEqual(SafeFS.permissions(of: d.keysFile), 0o600)
        let yaml = box.read(d.gatewayConfig)
        for secret in ["acme-secret", "studio-secret", "old-gateway-secret"] { XCTAssertFalse(yaml.contains(secret)) }
        XCTAssertTrue(yaml.contains("\"alpha-1\": [\"alpha-2\"]"))
        XCTAssertEqual(d.providers().map(\.hasKey), [true, true])

        // Again: the same providers, updated in place.
        XCTAssertEqual(try d.importExisting(from: box.home.appendingPathComponent("gateway-src")).providers, ["acme", "model-studio"])
        XCTAssertEqual(d.config().providers.count, 2)
    }

    func testImportFromAnotherFolderAndNothingThere() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        XCTAssertThrowsError(try d.importExisting(from: box.home.appendingPathComponent("nowhere")))
        let src = try box.mkdir("old-gateway")
        try box.write("old-gateway/litellm.yaml", legacyYAML)
        // Without its .env the addresses (environment references) cannot be resolved.
        XCTAssertThrowsError(try d.importExisting(from: src))
        try box.write("old-gateway/.env", legacyEnv)
        XCTAssertEqual(try d.importExisting(from: src).providers, ["acme", "model-studio"])
    }

    // MARK: Delegating

    func testDelegateRunsClaudeReadOnlyThroughTheGateway() throws {
        let (box, env, runner, claude) = try setup(extraEnv: ["ANTHROPIC_API_KEY": "caller-key"])
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        let work = try box.mkdir("work")

        let result = try d.delegate(Delegates.Request(task: "summarise the repo", directory: work.path, model: "alpha-2"))
        XCTAssertEqual(result.status, 0)
        let call = try XCTUnwrap(runner.calls.last { $0.executable == claude })
        XCTAssertEqual(
            call.args,
            [
                "-p", "summarise the repo", "--bare", "--model", "alpha-2", "--add-dir", work.path,
                "--settings", d.childSettingsFile.path, "--permission-mode", "plan", "--allowedTools", "Read,Grep,Glob",
            ])
        XCTAssertEqual(call.directory?.path, work.path)
        let e = try XCTUnwrap(call.env)
        XCTAssertNil(e["ANTHROPIC_API_KEY"])
        XCTAssertEqual(e["ANTHROPIC_BASE_URL"], "http://127.0.0.1:\(Delegates.port)")
        XCTAssertEqual(e["ANTHROPIC_MODEL"], "alpha-2")
        XCTAssertEqual(e["ANTHROPIC_SMALL_FAST_MODEL"], "alpha-2")
        XCTAssertEqual(e["ANTHROPIC_DEFAULT_HAIKU_MODEL"], "alpha-2")
        XCTAssertEqual(e["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"], "1")
        XCTAssertNil(e["CLAUDE_CODE_MAX_CONTEXT_TOKENS"])
        let token = try XCTUnwrap(e["ANTHROPIC_AUTH_TOKEN"])
        XCTAssertTrue(token.hasPrefix("sk-spillover-"))
        XCTAssertTrue(box.read(d.keysFile).contains("SPILLOVER_GATEWAY_KEY=\(token)"))
        XCTAssertFalse(e.values.contains(providerKey), "the agent never sees a provider key")
        XCTAssertFalse(runner.calls.contains { $0.args.contains(providerKey) })
    }

    func testDelegateWidensOnlyWhenAsked() throws {
        let (box, env, runner, claude) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        let work = try box.mkdir("work")
        func run(_ r: Delegates.Request) throws -> [String] {
            _ = try d.delegate(r)
            return try XCTUnwrap(runner.calls.last { $0.executable == claude }).args
        }
        func tail(_ args: [String]) -> [String] { Array(args.suffix(4)) }

        XCTAssertEqual(
            tail(try run(.init(task: "t", directory: work.path, write: true))),
            ["--permission-mode", "acceptEdits", "--allowedTools", "Read,Grep,Glob,Edit,Write"])
        XCTAssertEqual(
            tail(try run(.init(task: "t", directory: work.path, bash: true))),
            ["--permission-mode", "acceptEdits", "--allowedTools", "Read,Grep,Glob,Bash"])
        XCTAssertEqual(
            tail(try run(.init(task: "t", directory: work.path, write: true, bash: true))),
            ["--permission-mode", "acceptEdits", "--allowedTools", "Read,Grep,Glob,Edit,Write,Bash"])
        XCTAssertEqual(
            tail(try run(.init(task: "t", directory: work.path, tools: "Read"))),
            ["--permission-mode", "plan", "--allowedTools", "Read"])
        // No -m: the configured default.
        XCTAssertEqual(try run(.init(task: "t", directory: work.path))[4], "alpha-1")

        XCTAssertThrowsError(try d.delegate(.init(task: "t", directory: work.path, model: "nope"))) {
            XCTAssertEqual($0 as? Delegates.DelegateError, .unknownModel("nope"))
        }
        XCTAssertThrowsError(try d.delegate(.init(task: "t", directory: work.appendingPathComponent("missing").path))) {
            XCTAssertEqual($0 as? Delegates.DelegateError, .notADirectory(work.appendingPathComponent("missing").path))
        }
        XCTAssertThrowsError(try d.delegate(.init(task: "  ", directory: work.path)))
    }

    func testDelegateNeedsAnInstalledGatewayWhenItIsDown() throws {
        let (box, env, runner, _) = try setup(up: false)
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        XCTAssertThrowsError(try d.delegate(.init(task: "t", directory: box.home.path))) {
            XCTAssertEqual($0 as? Delegates.DelegateError, .notInstalled)
        }
    }

    // MARK: Gateway

    func testGatewayStartsDetachedWithoutAServiceManagerAndGetsNoKeys() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        try markInstalled(d)
        let started = Locked(false)
        runner.handler = { exe, _ in
            if exe.hasSuffix("/curl") { return CommandResult(status: started.value ? 0 : 7) }
            if exe == d.venvPython.path {
                started.value = true
                return CommandResult(status: 0, stdout: "4242\n")
            }
            return CommandResult(status: 0)
        }
        XCTAssertNil(try d.startGateway(), "the process id comes from the launcher's own record")
        let sh = try XCTUnwrap(runner.calls.first { $0.executable == d.venvPython.path })
        XCTAssertEqual(
            Array(sh.args.dropFirst(3)),
            [d.venvPython.path, "-I", d.launcherFile.path, String(Delegates.port), "--rev", String(GatewayLauncher.revision)])
        XCTAssertTrue(sh.args[2].contains("close_fds=True"))
        XCTAssertEqual(Array(sh.args.prefix(2)), ["-I", "-c"], "no modules from the caller's folder")
        XCTAssertEqual(sh.directory?.path, d.folder.path)
        XCTAssertFalse(sh.args.joined().contains(providerKey))
        XCTAssertFalse((sh.env ?? [:]).values.contains(providerKey), "the launcher reads the keys itself")
        XCTAssertEqual(box.read(d.launcherFile), GatewayLauncher.script)
        XCTAssertEqual(SafeFS.permissions(of: d.ledger), 0o600)
        XCTAssertFalse(box.read(d.loggerFile).isEmpty)

        // Already up: nothing started.
        let calls = runner.calls.filter { $0.executable == d.venvPython.path }.count
        try d.startGateway()
        XCTAssertEqual(runner.calls.filter { $0.executable == d.venvPython.path }.count, calls)
        XCTAssertTrue(try XCTUnwrap(d.gatewayStatus().serviceNote).contains("detached"))
    }

    func testGatewayErrorsNeverCarryKeys() throws {
        let (box, env, runner, _) = try setup(up: false)
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        try markInstalled(d)
        let key = providerKey
        runner.handler = { exe, _ in
            if exe.hasSuffix("/curl") { return CommandResult(status: 7) }
            return CommandResult(status: 1, stderr: "could not start with ACME_API_KEY=\(key)")
        }
        XCTAssertThrowsError(try d.startGateway()) { error in
            XCTAssertFalse(error.localizedDescription.contains(key))
            XCTAssertTrue(error.localizedDescription.contains(Redaction.marker))
        }
        try Data("boom \(key)\n".utf8).write(to: d.logFile)
        XCTAssertFalse(d.logTail().contains(key))
    }

    func testCheckSendsTheGatewayKeyOnStandardInput() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        _ = try d.delegate(.init(task: "t", directory: box.home.path))  // makes the gateway key
        runner.handler = { exe, _ in CommandResult(status: 0, stdout: exe.hasSuffix("/curl") ? self.reply("alpha-2") : "") }
        let result = d.checkGateway(model: "alpha-2")
        XCTAssertEqual(result.model, "alpha-2")
        XCTAssertTrue(result.ok)
        let call = try XCTUnwrap(runner.calls.last { $0.executable.hasSuffix("/curl") })
        XCTAssertTrue(call.args.contains("http://127.0.0.1:\(Delegates.port)/v1/messages"))
        XCTAssertTrue(call.args.contains("-D"), "headers are read to spot a fallback")
        XCTAssertFalse(call.args.joined().contains("sk-spillover-"))
        XCTAssertTrue(String(decoding: call.stdin ?? Data(), as: UTF8.self).contains("x-api-key: sk-spillover-"))
    }

    func testAProviderWithoutAKeyIsInNeitherTheGatewayNorThePicker() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        try d.addProvider(name: "lab-box", kind: .openai, baseURL: "https://lab.example/v1", models: ["vision-7"])

        let served = { Delegates.parseLiteLLM(box.read(d.gatewayConfig)).models.map(\.name) }
        XCTAssertFalse(served().contains("vision-7"))
        XCTAssertFalse(box.read(d.childSettingsFile).contains("vision-7"), "the picker offers only what the gateway serves")
        XCTAssertTrue(box.read(d.childSettingsFile).contains("alpha-1"))
        let keyed = Delegates.keyed(d.config(), keys: d.loadKeys())
        XCTAssertEqual(Delegates.servedModels(d.config(), keyed: keyed), served())
        XCTAssertEqual(
            Delegates.notServed("vision-7", config: d.config(), keyed: keyed),
            "not in the gateway: 'lab-box' has no key (set one: spillover delegate key lab-box)")
        XCTAssertNil(Delegates.notServed("alpha-1", config: d.config(), keyed: keyed))
        XCTAssertNil(Delegates.notServed("claude-sonnet-5", config: d.config(), keyed: keyed), "the picker's alias is served")

        try d.setKey("lab-box", key: "lb-test-key-000")
        XCTAssertTrue(served().contains("vision-7"))
        XCTAssertTrue(box.read(d.childSettingsFile).contains("vision-7"))
        XCTAssertEqual(Delegates.servedModels(d.config(), keyed: Delegates.keyed(d.config(), keys: d.loadKeys())), served())
    }

    func testCheckSendsNothingForAModelTheGatewayDoesNotServe() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        try d.addProvider(name: "lab-box", kind: .openai, baseURL: "https://lab.example/v1", models: ["vision-7"])
        _ = try d.delegate(.init(task: "t", directory: box.home.path))  // makes the gateway key
        runner.handler = { exe, args in
            guard exe.hasSuffix("/curl") else { return CommandResult(status: 0) }
            let asked = ["alpha-1", "alpha-2", "auto-pick"].first { m in args.contains { $0.contains("\"model\":\"\(m)\"") } }
            return CommandResult(status: 0, stdout: asked.map { self.reply($0) } ?? "")
        }
        let found = d.checkModels()
        XCTAssertEqual(found["alpha-1"]?.ok, true)
        XCTAssertEqual(found["vision-7"]?.ok, false)
        XCTAssertEqual(found["vision-7"]?.notServed?.contains("'lab-box' has no key"), true)
        XCTAssertNil(found["alpha-1"]?.notServed)
        let sent = runner.calls.filter { $0.executable.hasSuffix("/curl") }.flatMap(\.args).joined(separator: " ")
        XCTAssertTrue(sent.contains("\"model\":\"alpha-1\""))
        XCTAssertFalse(sent.contains("vision-7"), "nothing is sent for a model the gateway does not have")

        let one = d.checkGateway(model: "vision-7")
        XCTAssertFalse(one.ok)
        XCTAssertNotNil(d.loadHealth()["vision-7"]?.notServed)
        XCTAssertEqual(d.state().modelHealth.first { $0.model == "vision-7" }?.notServed, d.loadHealth()["vision-7"]?.notServed)
        // An older health file without the field still reads.
        let old = try JSONDecoder().decode([String: Delegates.ModelHealth].self, from: Data(#"{"m":{"ok":true,"checkedAt":1}}"#.utf8))
        XCTAssertNil(old["m"]?.notServed)
    }

    func testInstallPinsLiteLLMAndPrisma() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        let litellm = d.litellmBinary
        runner.handler = { exe, args in
            if args.contains("pip") {
                try? FileManager.default.createDirectory(at: litellm.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: litellm.path, contents: Data(), attributes: [.posixPermissions: 0o755])
            }
            return CommandResult(status: 0)
        }
        XCTAssertFalse(d.isInstalled)
        try d.installGateway()
        XCTAssertTrue(d.isInstalled)
        let venv = try XCTUnwrap(runner.calls.first)
        XCTAssertTrue(venv.executable.range(of: "/python3(\\.1[0-3])?$", options: .regularExpression) != nil, venv.executable)
        XCTAssertEqual(venv.args, ["-m", "venv", "--clear", d.venv.path])
        let pip = try XCTUnwrap(runner.calls.last)
        XCTAssertEqual(pip.executable, d.venv.appendingPathComponent("bin/python").path)
        XCTAssertTrue(pip.args.contains("litellm[proxy]==\(Delegates.litellmVersion)"))
        XCTAssertEqual([venv.directory?.path, pip.directory?.path], [d.folder.path, d.folder.path])
        XCTAssertTrue(pip.args.contains("prisma==\(Delegates.prismaVersion)"))
        let count = runner.calls.count
        try d.installGateway()
        XCTAssertEqual(runner.calls.count, count, "installed: nothing to do")
    }

    // MARK: Usage

    func testUsageSummaryPerModelPerDay() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        let now = Date()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSS'+00:00'"
        func row(_ date: Date, _ model: String, _ outcome: String, _ i: Int, _ o: Int) -> String {
            "{\"ts\": \"\(f.string(from: date))\", \"model\": \"\(model)\", \"outcome\": \"\(outcome)\", \"input_tokens\": \(i), \"output_tokens\": \(o)}"
        }
        let lines = [
            row(now, "alpha-1", "success", 1000, 20),
            row(now, "alpha-1", "failure", 0, 0),
            row(now, "alpha-2", "success", 500, 10),
            row(now.addingTimeInterval(-3 * 86400), "alpha-1", "success", 300, 3),
            row(now.addingTimeInterval(-10 * 86400), "alpha-1", "success", 7000, 70),
            "not json",
            "{\"ts\": null}",
        ]
        try box.write(".spillover/delegate/usage.jsonl", lines.joined(separator: "\n") + "\n")

        let all = d.usage()
        XCTAssertEqual(all.count, 4)
        let today = Delegates.day(now)
        let todays = all.filter { $0.day == today }
        XCTAssertEqual(todays.map(\.model), ["alpha-1", "alpha-2"])
        XCTAssertEqual(todays[0].requests, 2)
        XCTAssertEqual(todays[0].failures, 1)
        XCTAssertEqual(todays[0].inputTokens, 1000)
        XCTAssertEqual(d.usage(since: today).count, 2)

        let state = d.state(now: now)
        XCTAssertEqual(state.usageToday, Delegates.Totals(requests: 3, failures: 1, inputTokens: 1500, outputTokens: 30))
        XCTAssertEqual(state.usage7Days.requests, 4)
        XCTAssertEqual(state.usage7Days.inputTokens, 1800)
        XCTAssertFalse(state.gatewayRunning)
        XCTAssertFalse(state.instructions)
    }

    // MARK: Parsing rules

    func testEnvParsingAndRendering() {
        let parsed = Delegates.parseEnv("# c\nexport A=1\nB = \"two words\"\nC='x'\nnot a pair\n\nD=\n")
        XCTAssertEqual(parsed, ["A": "1", "B": "two words", "C": "x", "D": ""])
        XCTAssertEqual(Delegates.parseEnv(Delegates.renderEnv(["X_API_KEY": "v=1"])), ["X_API_KEY": "v=1"])
        XCTAssertEqual(Delegates.keyName(for: "model-studio"), "MODEL_STUDIO_API_KEY")
        XCTAssertEqual(Delegates.providerName(keyVariable: "MODEL_STUDIO_API_KEY", baseURL: "https://x.example"), "model-studio")
        XCTAssertEqual(Delegates.providerName(keyVariable: nil, baseURL: "https://api.example.com/v1"), "api")
        XCTAssertTrue(Delegates.isModel("name=upstream/model:7b"))
        XCTAssertFalse(Delegates.isModel("a=b=c"))
        XCTAssertFalse(Delegates.isModel("=b"))
    }

    func testAMissingVenvPackageSaysWhatToInstall() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        runner.handler = { _, args in
            args.contains("venv")
                ? CommandResult(status: 1, stdout: "The virtual environment was not created successfully because ensurepip is not available.")
                : CommandResult(status: 0)
        }
        XCTAssertThrowsError(try d.installGateway()) { error in
            XCTAssertTrue("\(error)".contains("-venv"), "\(error)")
        }
    }

    // MARK: Tiers and how often

    func testEachTierUsesItsOwnModelOrStandards() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        try d.setDefault("alpha-1")
        try d.setTier(.quick, model: "alpha-2", claude: .haiku)
        let noon = ISO8601DateFormatter().date(from: "2026-12-12T12:00:00Z")!
        let utc = TimeZone(identifier: "UTC")!
        let c = d.config()
        XCTAssertEqual(Delegates.model(for: .quick, at: noon, config: c, timeZone: utc), "alpha-2")
        XCTAssertEqual(Delegates.model(for: .heavy, at: noon, config: c, timeZone: utc), "alpha-1", "no model of its own: Standard's")
        XCTAssertEqual(c.route(.quick).claude, .haiku)
        // A night model belongs to a tier with its own model; Standard's night model is the default's.
        XCTAssertThrowsError(try d.setTier(.heavy, night: ["alpha-2"]))
        try d.setTier(.standard, night: ["alpha-2"])
        let late = ISO8601DateFormatter().date(from: "2026-12-12T20:00:00Z")!
        XCTAssertEqual(Delegates.model(for: .heavy, at: late, config: d.config(), timeZone: utc), "alpha-2")
        XCTAssertEqual(Delegates.model(for: .quick, at: late, config: d.config(), timeZone: utc), "alpha-2", "its own, no night model")
        // Back to Standard's, and an unknown model is refused.
        try d.setTier(.quick, useStandard: true)
        XCTAssertNil(d.config().route(.quick).model)
        XCTAssertEqual(d.config().route(.quick).claude, .haiku, "the Claude subagent stays")
        XCTAssertThrowsError(try d.setTier(.quick, model: "nope"))
    }

    func testRemovingAModelTakesItOutOfItsTier() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        try d.setTier(.heavy, model: "alpha-2", night: "alpha-1")
        try d.setModels("acme", ["alpha-1"])
        XCTAssertEqual(d.config().route(.heavy), Delegates.Route())
    }

    func testTheBlockFollowsTheTiersAndHowOften() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        try d.setTier(.quick, model: "alpha-2", claude: .haiku)
        try d.enableInstructions()
        XCTAssertTrue(box.read(d.claudeMd).contains("`spillover delegate --tier quick \"task\"` (alpha-2)"))
        XCTAssertTrue(box.read(d.claudeMd).contains("`model: \"haiku\"`"))
        // Changing a setting rewrites the block that is on.
        try d.setFrequency(.rarely)
        XCTAssertTrue(box.read(d.claudeMd).contains("Delegate only large bulk jobs"))
        try d.setFrequency(.often)
        XCTAssertTrue(box.read(d.claudeMd).contains("Delegate by default"))
        XCTAssertEqual(box.read(d.claudeMd).components(separatedBy: Delegates.startMarker).count, 2, "one block")
        XCTAssertEqual(d.state().instructionsPreview + "\n", box.read(d.claudeMd))
        // Off: settings changes leave the file alone.
        try d.disableInstructions()
        try d.setFrequency(.balanced)
        XCTAssertFalse(box.read(d.claudeMd).contains(Delegates.startMarker))
    }

    /// curl's `-D -` output for a reply from `answeredBy`, with `fallbacks` tries at other models.
    private func reply(_ answeredBy: String, fallbacks: Int = 0) -> String {
        "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\nx-litellm-attempted-fallbacks: \(fallbacks)\r\n\r\n"
            + "{\"model\":\"\(answeredBy)\",\"content\":[]}"
    }

    func testATierKeepsAnOrderedListByDayAndAtNight() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        try d.setTier(.heavy, models: ["alpha-2", "alpha-1", "alpha-2"], night: ["alpha-1"])
        let r = d.config().route(.heavy)
        XCTAssertEqual(r.models, ["alpha-2", "alpha-1"], "duplicates go")
        XCTAssertEqual(r.nightModels, ["alpha-1"])
        let utc = TimeZone(identifier: "UTC")!
        let noon = ISO8601DateFormatter().date(from: "2026-12-12T12:00:00Z")!
        let late = ISO8601DateFormatter().date(from: "2026-12-12T20:00:00Z")!
        XCTAssertEqual(Delegates.candidates(for: .heavy, at: noon, config: d.config(), timeZone: utc), ["alpha-2", "alpha-1"])
        XCTAssertEqual(Delegates.candidates(for: .heavy, at: late, config: d.config(), timeZone: utc), ["alpha-1", "alpha-2"],
            "at night the night list first, then the day list")
        // Standard's first models stay the default and night model.
        try d.setTier(.standard, models: ["alpha-1", "alpha-2"], night: ["alpha-2"])
        XCTAssertEqual(d.config().defaultModel, "alpha-1")
        XCTAssertEqual(d.config().nightModel, "alpha-2")
        XCTAssertThrowsError(try d.setTier(.standard, models: []))
    }

    func testSettingsFromTheOneModelVersionStillRead() throws {
        let json = #"{"model":"alpha-2","nightModel":"alpha-1","claude":"haiku"}"#
        let r = try JSONDecoder().decode(Delegates.Route.self, from: Data(json.utf8))
        XCTAssertEqual(r, Delegates.Route(models: ["alpha-2"], nightModels: ["alpha-1"], claude: .haiku))
        let back = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        XCTAssertTrue(back.contains("\"models\"") && !back.contains("\"model\""))
    }

    func testAModelTheGatewayQuietlyReplacedCountsAsFailing() {
        XCTAssertTrue(Delegates.probeVerdict(model: "alpha-1", output: reply("alpha-1")).ok)
        XCTAssertTrue(Delegates.probeVerdict(model: "alpha-1", output: reply("acme/alpha-1")).ok)
        let swapped = Delegates.probeVerdict(model: "alpha-1", output: reply("alpha-2"))
        XCTAssertFalse(swapped.ok)
        XCTAssertEqual(swapped.answeredBy, "alpha-2")
        XCTAssertFalse(Delegates.probeVerdict(model: "alpha-1", output: reply("alpha-1", fallbacks: 1)).ok)
        XCTAssertFalse(Delegates.probeVerdict(model: "alpha-1", output: "HTTP/1.1 500 Internal\r\n\r\n{}").ok)
        XCTAssertFalse(Delegates.probeVerdict(model: "alpha-1", output: "").ok)
    }

    func testRunsSkipFailingModelsAndTheBlockNamesWorkingOnes() throws {
        let (box, env, runner, _) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        try d.setTier(.quick, models: ["alpha-1", "alpha-2"])
        try d.enableInstructions()
        XCTAssertTrue(box.read(d.claudeMd).contains("(alpha-1, then alpha-2)"))
        _ = try d.delegate(.init(task: "t", directory: box.home.path))  // makes the gateway key
        // alpha-1 is quietly answered by alpha-2.
        runner.handler = { exe, args in
            guard exe.hasSuffix("/curl") else { return CommandResult(status: 0) }
            guard let body = args.last(where: { $0.hasPrefix("{") }) else { return CommandResult(status: 0) }
            return CommandResult(status: 0, stdout: self.reply("alpha-2", fallbacks: body.contains("alpha-1") ? 1 : 0))
        }
        let found = d.checkModels()
        XCTAssertEqual(found["alpha-1"]?.ok, false)
        XCTAssertEqual(found["alpha-2"]?.ok, true)
        XCTAssertEqual(d.model(for: .quick), "alpha-2")
        XCTAssertEqual(d.candidates(for: .quick), ["alpha-2", "alpha-1"], "a failing model is tried last")
        XCTAssertTrue(box.read(d.claudeMd).contains("(alpha-2)"), "the block follows what works")
        XCTAssertNotNil(found["auto-pick"], "a model no tier uses is checked too")
        XCTAssertEqual(d.state().modelHealth.map(\.model), ["alpha-1", "alpha-2", "auto-pick"])
    }

    func testARunMovesOnWhenItsModelStopsAnswering() throws {
        let (box, env, runner, claude) = try setup()
        defer { withExtendedLifetime(box) {} }
        let d = Delegates(env: env, runner: runner)
        try configured(d)
        try d.setTier(.quick, models: ["alpha-1", "alpha-2"])
        _ = try d.delegate(.init(task: "t", directory: box.home.path))
        runner.handler = { exe, args in
            if exe.hasSuffix("/curl") {
                guard let body = args.last(where: { $0.hasPrefix("{") }) else { return CommandResult(status: 0) }
                return CommandResult(status: 0, stdout: self.reply(body.contains("alpha-1") ? "alpha-2" : "alpha-2", fallbacks: body.contains("alpha-1") ? 1 : 0))
            }
            if exe == claude { return CommandResult(status: args.contains("alpha-1") ? 1 : 0, stdout: "done") }
            return CommandResult(status: 0)
        }
        var quick = Delegates.Request(task: "t", directory: box.home.path)
        quick.tier = .quick
        let r = try d.delegate(quick)
        XCTAssertEqual(r.status, 0)
        let models = runner.calls.filter { $0.executable == claude }.suffix(2).compactMap { c in c.args.firstIndex(of: "--model").map { c.args[$0 + 1] } }
        XCTAssertEqual(models, ["alpha-1", "alpha-2"])
        XCTAssertEqual(d.loadHealth()["alpha-1"]?.ok, false)
        // A task that failed with a working model is not run again.
        runner.handler = { exe, _ in exe == claude ? CommandResult(status: 1) : CommandResult(status: 0, stdout: self.reply("alpha-2")) }
        let before = runner.calls.count
        _ = try d.delegate(quick)
        XCTAssertEqual(runner.calls[before...].filter { $0.executable == claude }.count, 1)
    }

    func testAHandWrittenDelegationSectionIsNoticed() {
        XCTAssertTrue(Delegates.hasOwnDelegationSection("# Notes\n\n# Offloading work to cheaper models\nuse my own script\n"))
        XCTAssertTrue(Delegates.hasOwnDelegationSection("## Delegating to cheaper models\n"))
        XCTAssertFalse(Delegates.hasOwnDelegationSection("# Notes\n\n" + Delegates.instructions + "\n"))
        XCTAssertFalse(Delegates.hasOwnDelegationSection("# Notes\nnothing here\n"))
    }

    func testUsageIsSummedPerModelAndPerDay() {
        let rows = [
            Delegates.UsageRow(day: "2026-12-11", model: "a", requests: 2, failures: 0, inputTokens: 10, outputTokens: 1),
            Delegates.UsageRow(day: "2026-12-12", model: "a", requests: 1, failures: 1, inputTokens: 5, outputTokens: 0),
            Delegates.UsageRow(day: "2026-12-12", model: "b", requests: 5, failures: 0, inputTokens: 1, outputTokens: 1),
        ]
        let models = Delegates.byModel(rows)
        XCTAssertEqual(models.map(\.model), ["b", "a"])
        XCTAssertEqual(models[1].requests, 3)
        XCTAssertEqual(models[1].failures, 1)
        let days = Delegates.byDay(rows, days: ["2026-12-10", "2026-12-11", "2026-12-12"])
        XCTAssertEqual(days.map(\.requests), [0, 2, 6])
        XCTAssertEqual(days.map(\.tokens), [0, 11, 7])
    }

    func testTheAgentGetsOnlyAShellEnvironmentAndTheGatewayKey() {
        let e = Delegates.childEnvironment(
            base: ["PATH": "/bin", "HOME": "/h", "LC_ALL": "C", "GITHUB_TOKEN": "t", "AWS_SECRET_ACCESS_KEY": "s", "ANTHROPIC_API_KEY": "k"],
            port: 34200, gatewayKey: "g", model: "m", maxContext: nil)
        XCTAssertEqual(e["PATH"], "/bin")
        XCTAssertEqual(e["LC_ALL"], "C")
        XCTAssertNil(e["GITHUB_TOKEN"])
        XCTAssertNil(e["AWS_SECRET_ACCESS_KEY"])
        XCTAssertNil(e["ANTHROPIC_API_KEY"])
        XCTAssertEqual(e["ANTHROPIC_AUTH_TOKEN"], "g")
    }
}

/// A value a test's runner handler can change.
private final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ value: T) { _value = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
