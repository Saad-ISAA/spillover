import Foundation

public struct CommandResult: Sendable, Equatable {
    public var status: Int32
    public var stdout: String
    public var stderr: String
    public var timedOut: Bool

    public init(status: Int32, stdout: String = "", stderr: String = "", timedOut: Bool = false) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }

    public var succeeded: Bool { status == 0 && !timedOut }
}

/// The only way Spillover starts another process (single entry point; fakes implement this in
/// tests). `Process` is not used anywhere else in the codebase (ArchitectureTests).
public protocol CommandRunning: Sendable {
    /// Run to completion with captured output. `env` replaces the environment when non-nil;
    /// `directory` is the working directory (the caller's when nil).
    func run(
        _ executable: String, _ args: [String], env: [String: String]?, timeout: TimeInterval,
        stdin: Data?, directory: URL?
    ) -> CommandResult

    /// Run with the caller's terminal attached (interactive login). Returns the exit status.
    func runInteractive(_ executable: String, _ args: [String], env: [String: String]?) -> Int32
}

extension CommandRunning {
    public func run(
        _ executable: String, _ args: [String], env: [String: String]?, timeout: TimeInterval
    ) -> CommandResult {
        run(executable, args, env: env, timeout: timeout, stdin: nil, directory: nil)
    }

    public func run(
        _ executable: String, _ args: [String], env: [String: String]?, timeout: TimeInterval,
        stdin: Data?
    ) -> CommandResult {
        run(executable, args, env: env, timeout: timeout, stdin: stdin, directory: nil)
    }
}

public struct SystemCommandRunner: CommandRunning {
    public init() {}

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var data = Data()
        func set(_ d: Data) {
            lock.lock()
            data = d
            lock.unlock()
        }
        func get() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    public func run(
        _ executable: String, _ args: [String], env: [String: String]?, timeout: TimeInterval,
        stdin: Data?, directory: URL?
    ) -> CommandResult {
        if let refusal = TestRunGuard.refusal(executable, args) { return CommandResult(status: -1, stderr: refusal) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        if let env { process.environment = env }
        if let directory { process.currentDirectoryURL = directory }
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let input = stdin.map { _ in Pipe() }
        if let input {
            process.standardInput = input
        } else {
            process.standardInput = FileHandle.nullDevice
        }

        // Told by the process itself when it ends. Waiting with waitUntilExit() on a worker thread
        // can miss the end of a program that finishes at once and then wait for the whole timeout.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do { try process.run() } catch {
            return CommandResult(status: -1, stderr: "\(error.localizedDescription)")
        }
        if let input, let stdin {
            // A program that exits before reading all of its input must not take this process
            // with it: writing to a pipe nobody reads raises SIGPIPE, which kills by default.
            Self.ignoreBrokenPipe(input.fileHandleForWriting)
            DispatchQueue.global().async {
                try? input.fileHandleForWriting.write(contentsOf: stdin)
                try? input.fileHandleForWriting.close()
            }
        }

        let outBox = Box()
        let errBox = Box()
        let readers = DispatchGroup()
        readers.enter()
        DispatchQueue.global().async {
            outBox.set(out.fileHandleForReading.readDataToEndOfFile())
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global().async {
            errBox.set(err.fileHandleForReading.readDataToEndOfFile())
            readers.leave()
        }

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            _ = exited.wait(timeout: .now() + 2)
        }
        _ = readers.wait(timeout: .now() + 2)

        return CommandResult(
            status: process.isRunning ? -1 : process.terminationStatus,
            stdout: String(decoding: outBox.get(), as: UTF8.self),
            stderr: String(decoding: errBox.get(), as: UTF8.self),
            timedOut: timedOut)
    }

    /// Makes a write to `handle` fail with EPIPE instead of raising SIGPIPE: per pipe on macOS,
    /// and for the whole process on Linux, which has no per-descriptor switch.
    static func ignoreBrokenPipe(_ handle: FileHandle) {
        #if canImport(Darwin)
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        #else
        _ = ignoreSIGPIPE
        #endif
    }

    #if !canImport(Darwin)
    private static let ignoreSIGPIPE: Void = { _ = signal(SIGPIPE, SIG_IGN) }()
    #endif

    public func runInteractive(
        _ executable: String, _ args: [String], env: [String: String]?
    ) -> Int32 {
        guard TestRunGuard.refusal(executable, args) == nil else { return -1 }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        if let env { process.environment = env }
        process.standardInput = FileHandle.standardInput
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError
        do { try process.run() } catch { return -1 }
        #if os(Linux)
        // Foundation on Linux starts the child in its own process group, so it is not the
        // terminal's foreground group: the first time it reads or configures the terminal it is
        // stopped (SIGTTIN/SIGTTOU) and the login never appears. Hand it the terminal, wake it in
        // case it already stopped, and take the terminal back once it exits.
        let ownsTerminal = isatty(STDIN_FILENO) == 1 && tcgetpgrp(STDIN_FILENO) == getpgrp()
        if ownsTerminal {
            signal(SIGTTOU, SIG_IGN)
            _ = tcsetpgrp(STDIN_FILENO, process.processIdentifier)
            SessionControl.wake(process.processIdentifier)
        }
        process.waitUntilExit()
        if ownsTerminal {
            _ = tcsetpgrp(STDIN_FILENO, getpgrp())
            signal(SIGTTOU, SIG_DFL)
        }
        #else
        process.waitUntilExit()
        #endif
        return process.terminationStatus
    }
}
