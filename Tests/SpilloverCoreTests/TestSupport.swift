import Foundation
import XCTest

@testable import SpilloverCore

/// A throwaway home directory per test. Nothing outside it is ever touched.
final class Sandbox {
    let root: URL
    let home: URL
    let env: SBEnvironment

    init(processEnv: [String: String] = [:], caseInsensitive: Bool = true) throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("spillover-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // Resolve /var -> /private/var so expectations match normalised paths.
        root = URL(fileURLWithPath: PathNormalizer.normalize(base.path, caseInsensitive: false)!.display)
        home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(
            at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: NSNumber(value: 0o755)])
        env = SBEnvironment(home: home, processEnv: processEnv, caseInsensitivePaths: caseInsensitive)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func mkdir(_ relative: String) throws -> URL {
        let url = home.appendingPathComponent(relative, isDirectory: true)
        try makeFolder(url, relative: relative)
        return url
    }

    /// Folders under ~/.spillover are made the way Spillover makes them (0700 whatever the umask),
    /// so the registry's "writable by other users" check sees what a real install leaves behind.
    private func makeFolder(_ url: URL, relative: String) throws {
        if relative == ".spillover" || relative.hasPrefix(".spillover/") {
            try SafeFS.ensureDir(url)
        } else {
            // Other folders (~/.claude, projects) get 0755 as Claude Code and a umask of 022 leave
            // them, so tests do not depend on the shell's umask.
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: NSNumber(value: 0o755)])
        }
    }

    @discardableResult
    func write(_ relative: String, _ text: String, mode: UInt16 = 0o644) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try makeFolder(url.deletingLastPathComponent(), relative: relative)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: mode)], ofItemAtPath: url.path)
        return url
    }

    /// An executable shell script standing in for a binary.
    @discardableResult
    func fakeExecutable(_ relative: String) throws -> URL {
        try write(relative, "#!/bin/sh\nexit 0\n", mode: 0o755)
    }

    func read(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
}

/// Records calls and answers with canned results.
final class FakeRunner: CommandRunning, @unchecked Sendable {
    struct Call: Equatable {
        let executable: String
        let args: [String]
        let env: [String: String]?
        let stdin: Data?
        var directory: URL? = nil
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    var handler: (String, [String]) -> CommandResult = { _, _ in CommandResult(status: 0) }

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return _calls
    }

    func run(
        _ executable: String, _ args: [String], env: [String: String]?, timeout: TimeInterval,
        stdin: Data?, directory: URL?
    ) -> CommandResult {
        lock.lock()
        _calls.append(Call(executable: executable, args: args, env: env, stdin: stdin, directory: directory))
        lock.unlock()
        return handler(executable, args)
    }

    func runInteractive(_ executable: String, _ args: [String], env: [String: String]?) -> Int32 {
        lock.lock()
        _calls.append(Call(executable: executable, args: args, env: env, stdin: nil))
        lock.unlock()
        return handler(executable, args).status
    }
}
