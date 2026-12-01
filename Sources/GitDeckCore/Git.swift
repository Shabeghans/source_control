import Foundation

/// One finished git invocation, for the output log.
public struct GitCommandLogEntry: Sendable, Identifiable {
    public let id: UUID
    public var program = "git"
    public let repoPath: String
    public let args: [String]
    public let exitCode: Int32
    public let output: String
    public let duration: TimeInterval
    public let date: Date
    public let readOnly: Bool

    public var commandLine: String {
        program + " " + args.map { $0.contains(" ") || $0.isEmpty ? "'\($0)'" : $0 }.joined(separator: " ")
    }
}

public struct GitResult: Sendable {
    public let exitCode: Int32
    public let stdoutData: Data
    public let stderr: String
    public var stdout: String { String(decoding: stdoutData, as: UTF8.self) }
}

public struct GitError: Error, LocalizedError, Sendable {
    public let args: [String]
    public let exitCode: Int32
    public let stderr: String
    public let stdout: String

    public init(args: [String], exitCode: Int32, stderr: String, stdout: String) {
        self.args = args
        self.exitCode = exitCode
        self.stderr = stderr
        self.stdout = stdout
    }

    public var errorDescription: String? {
        let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let out = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = err.isEmpty ? out : err
        let cmd = args.first(where: { !$0.hasPrefix("-") && !$0.contains("=") }) ?? "command"
        return body.isEmpty ? "git \(cmd) failed (exit code \(exitCode))" : body
    }
}

/// Limits how many git processes run at once across every repository.
actor AsyncSemaphore {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ count: Int) { available = count }

    func wait() async {
        if available > 0 { available -= 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func signal() {
        if waiters.isEmpty { available += 1 } else { waiters.removeFirst().resume() }
    }
}

private final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func set(_ p: Process) {
        lock.lock(); defer { lock.unlock() }
        process = p
        if cancelled { p.terminate() }
    }

    func terminate() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if let p = process, p.isRunning { p.terminate() }
    }
}

private final class DataBox: @unchecked Sendable { var data = Data() }

/// Runs the git CLI. Shared by every repository; caps concurrency globally.
public final class Git: Sendable {
    public let executable: String
    public let environment: [String: String]
    private let limiter: AsyncSemaphore
    private let logger: @Sendable (GitCommandLogEntry) -> Void

    public init(executable: String, environment: [String: String], maxConcurrent: Int = 6,
                logger: @escaping @Sendable (GitCommandLogEntry) -> Void = { _ in }) {
        self.executable = executable
        var env = environment
        env["GIT_TERMINAL_PROMPT"] = "0"   // fail instead of hanging on a credential prompt
        env["GIT_EDITOR"] = "true"         // never wait for an editor (merge messages, rebase --continue)
        env["GIT_SEQUENCE_EDITOR"] = "true"
        env["GIT_PAGER"] = "cat"
        env["PAGER"] = "cat"
        env.removeValue(forKey: "GIT_DIR")
        env.removeValue(forKey: "GIT_WORK_TREE")
        env.removeValue(forKey: "GIT_INDEX_FILE")
        self.environment = env
        self.limiter = AsyncSemaphore(maxConcurrent)
        self.logger = logger
    }

    /// Runs `git <args>` in `directory`.
    /// - readOnly: sets GIT_OPTIONAL_LOCKS=0 so reads never take index.lock (and never trigger file events).
    /// - allowedExitCodes: exit codes that are not errors.
    @discardableResult
    public func run(_ args: [String], in directory: String, readOnly: Bool = false, input: Data? = nil,
                    extraEnvironment: [String: String] = [:], allowedExitCodes: Set<Int32> = [0]) async throws -> GitResult {
        var env = environment
        if readOnly { env["GIT_OPTIONAL_LOCKS"] = "0" }
        for (k, v) in extraEnvironment { env[k] = v }
        let fullArgs = ["-c", "core.quotepath=off", "-c", "color.ui=false"] + args

        await limiter.wait()
        let start = Date()
        let outcome: Result<(Int32, Data, Data), Error>
        do {
            outcome = .success(try await Self.execute(executable: executable, args: fullArgs, directory: directory,
                                                      environment: env, input: input))
        } catch {
            outcome = .failure(error)
        }
        await limiter.signal()

        switch outcome {
        case .failure(let error):
            logger(GitCommandLogEntry(id: UUID(), repoPath: directory, args: args, exitCode: -1,
                                      output: error.localizedDescription, duration: Date().timeIntervalSince(start),
                                      date: start, readOnly: readOnly))
            throw error
        case .success(let (code, out, errData)):
            let stderr = String(decoding: errData, as: UTF8.self)
            var logged = stderr
            if !readOnly || code != 0 {
                let outText = String(decoding: out.prefix(4000), as: UTF8.self)
                logged = [outText, stderr].filter { !$0.isEmpty }.joined(separator: "\n")
            }
            logger(GitCommandLogEntry(id: UUID(), repoPath: directory, args: args, exitCode: code,
                                      output: String(logged.prefix(8000)), duration: Date().timeIntervalSince(start),
                                      date: start, readOnly: readOnly))
            try Task.checkCancellation()
            if !allowedExitCodes.contains(code) {
                throw GitError(args: args, exitCode: code, stderr: stderr, stdout: String(decoding: out.prefix(4000), as: UTF8.self))
            }
            return GitResult(exitCode: code, stdoutData: out, stderr: stderr)
        }
    }

    /// Runs another program (e.g. the GitHub CLI) with the same environment, concurrency limit and logging.
    @discardableResult
    public func runProgram(_ path: String, _ args: [String], in directory: String,
                           extraEnvironment: [String: String] = [:], allowedExitCodes: Set<Int32> = [0]) async throws -> GitResult {
        var env = environment
        for (k, v) in extraEnvironment { env[k] = v }
        let name = (path as NSString).lastPathComponent
        await limiter.wait()
        let start = Date()
        let outcome: Result<(Int32, Data, Data), Error>
        do {
            outcome = .success(try await Self.execute(executable: path, args: args, directory: directory, environment: env, input: nil))
        } catch {
            outcome = .failure(error)
        }
        await limiter.signal()
        switch outcome {
        case .failure(let error):
            var entry = GitCommandLogEntry(id: UUID(), repoPath: directory, args: args, exitCode: -1, output: error.localizedDescription,
                                           duration: Date().timeIntervalSince(start), date: start, readOnly: false)
            entry.program = name
            logger(entry)
            throw error
        case .success(let (code, out, errData)):
            let stdout = String(decoding: out, as: UTF8.self), stderr = String(decoding: errData, as: UTF8.self)
            var entry = GitCommandLogEntry(id: UUID(), repoPath: directory, args: args, exitCode: code,
                                           output: String([stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n").prefix(8000)),
                                           duration: Date().timeIntervalSince(start), date: start, readOnly: false)
            entry.program = name
            logger(entry)
            if !allowedExitCodes.contains(code) {
                throw GitError(args: [name] + args, exitCode: code, stderr: stderr, stdout: String(stdout.prefix(4000)))
            }
            return GitResult(exitCode: code, stdoutData: out, stderr: stderr)
        }
    }

    /// Spawns the process on a GCD thread, reading stdout and stderr concurrently so neither pipe fills up.
    static func execute(executable: String, args: [String], directory: String, environment: [String: String],
                        input: Data?) async throws -> (Int32, Data, Data) {
        let box = ProcessBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Int32, Data, Data), Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: executable)
                    p.arguments = args
                    p.currentDirectoryURL = URL(fileURLWithPath: directory)
                    p.environment = environment
                    let outPipe = Pipe(), errPipe = Pipe()
                    p.standardOutput = outPipe
                    p.standardError = errPipe
                    let inPipe: Pipe? = input == nil ? nil : Pipe()
                    p.standardInput = inPipe ?? FileHandle.nullDevice
                    do {
                        try p.run()
                    } catch {
                        cont.resume(throwing: error)
                        return
                    }
                    box.set(p)
                    if let inPipe, let input {
                        let writer = inPipe.fileHandleForWriting
                        DispatchQueue.global(qos: .userInitiated).async {
                            try? writer.write(contentsOf: input)
                            try? writer.close()
                        }
                    }
                    let errBox = DataBox()
                    let group = DispatchGroup()
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    let out = outPipe.fileHandleForReading.readDataToEndOfFile()
                    group.wait()
                    p.waitUntilExit()
                    cont.resume(returning: (p.terminationStatus, out, errBox.data))
                }
            }
        } onCancel: {
            box.terminate()
        }
    }
}

/// Runs operations one after another, in the order they were enqueued.
/// Each repository has one, so mutating commands never collide on index.lock.
public actor SerialQueue {
    private var tail: Task<Void, Never>?

    public init() {}

    public func enqueue<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = tail
        let task = Task<T, Error> {
            await previous?.value
            return try await operation()
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }
}
