import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum TerminationReason: Sendable, Equatable {
    case exit
    case signal(Int32)
    case timeout
    case startFailed
}

public struct CommandResult: Sendable {
    public let exitCode: Int32?
    public let terminationStatus: Int32?
    public let stdout: Data
    public let stderr: Data
    public let stdoutTruncated: Bool
    public let stderrTruncated: Bool
    public let outputMayBeIncomplete: Bool
    public let reason: TerminationReason

    public init(
        exitCode: Int32?, terminationStatus: Int32?, stdout: Data, stderr: Data,
        stdoutTruncated: Bool, stderrTruncated: Bool, outputMayBeIncomplete: Bool,
        reason: TerminationReason
    ) {
        self.exitCode = exitCode
        self.terminationStatus = terminationStatus
        self.stdout = stdout
        self.stderr = stderr
        self.stdoutTruncated = stdoutTruncated
        self.stderrTruncated = stderrTruncated
        self.outputMayBeIncomplete = outputMayBeIncomplete
        self.reason = reason
    }
}

public struct ProcessRunnerConfig: Sendable {
    public let maxOutputSize: Int
    public let timeout: TimeInterval

    public static let packageFinder = Self(maxOutputSize: 10 * 1024 * 1024, timeout: 60)
    public static let production = Self(maxOutputSize: 10 * 1024 * 1024, timeout: 30)
    public static let testing = Self(maxOutputSize: 256 * 1024, timeout: 5)

    public init(maxOutputSize: Int, timeout: TimeInterval) {
        precondition(maxOutputSize >= 0 && timeout.isFinite && timeout >= 0)
        self.maxOutputSize = maxOutputSize
        self.timeout = timeout
    }

    public static func canonicalize(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}

public protocol CommandRunning: Sendable {
    func run(executable: String, arguments: [String], environment: [String: String]) async -> CommandResult
}

extension CommandRunning {
    public func run(executable: String, arguments: [String]) async -> CommandResult {
        await run(executable: executable, arguments: arguments, environment: [:])
    }
}

public final class ProcessRunner: CommandRunning {
    private let config: ProcessRunnerConfig

    public init(config: ProcessRunnerConfig = .production) {
        self.config = config
    }

    public func run(executable: String, arguments: [String], environment: [String: String] = [:]) async -> CommandResult {
        await withCheckedContinuation { continuation in
            // Blocking process waits belong on a dispatch worker, outside Swift's cooperative pool.
            DispatchQueue.global().async {
                continuation.resume(returning: self.execute(executable, arguments, environment))
            }
        }
    }

    private func execute(_ executable: String, _ arguments: [String], _ environment: [String: String]) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return CommandResult(
                exitCode: nil, terminationStatus: nil, stdout: Data(), stderr: Data(),
                stdoutTruncated: false, stderrTruncated: false, outputMayBeIncomplete: true, reason: .startFailed
            )
        }

        let deadline = DispatchTime.now() + config.timeout
        let drained = DispatchGroup()
        let output = PipeCapture(stdout.fileHandleForReading, limit: config.maxOutputSize, group: drained)
        let errors = PipeCapture(stderr.fileHandleForReading, limit: config.maxOutputSize, group: drained)
        let timedOut = exited.wait(timeout: deadline) == .timedOut
        if timedOut && process.isRunning {
            process.terminate()
            if exited.wait(timeout: .now() + .milliseconds(200)) == .timedOut && process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                // A descendant may still have inherited a pipe from the terminated process.
                _ = exited.wait(timeout: .now() + .milliseconds(500))
            }
        }

        // Normally EOF follows exit. Bound the wait if another process still holds a writer.
        let reachedEOF = drained.wait(timeout: max(deadline, .now() + .milliseconds(200))) == .success
        let out = output.finish()
        let err = errors.finish()
        let status: Int32? = process.isRunning ? nil : process.terminationStatus
        let reason: TerminationReason
        if timedOut {
            reason = .timeout
        } else if process.terminationReason == .uncaughtSignal {
            reason = .signal(process.terminationStatus)
        } else {
            reason = .exit
        }

        return CommandResult(
            exitCode: timedOut ? nil : status, terminationStatus: status, stdout: out.bytes, stderr: err.bytes,
            stdoutTruncated: out.truncated, stderrTruncated: err.truncated,
            outputMayBeIncomplete: timedOut || !reachedEOF || out.readFailed || err.readFailed,
            reason: reason
        )
    }
}

// DispatchIO drains each stream through EOF, even after the retained prefix reaches its limit.
private final class PipeCapture: @unchecked Sendable {
    struct Output {
        var bytes = Data()
        var truncated = false
        var readFailed = false
    }

    private let channel: DispatchIO
    private let lock = NSLock()
    private var output = Output()

    init(_ handle: FileHandle, limit: Int, group: DispatchGroup) {
        let queue = DispatchQueue(label: "SweepPkgCore.PipeCapture")
        channel = DispatchIO(type: .stream, fileDescriptor: handle.fileDescriptor, queue: queue) { _ in
            // DispatchIO borrows the descriptor. Keep its owner alive until cleanup.
            withExtendedLifetime(handle) {}
        }
        channel.setLimit(lowWater: 1)
        channel.setLimit(highWater: 64 * 1024)
        group.enter()
        channel.read(offset: 0, length: Int.max, queue: queue) { [self] done, chunk, error in
            lock.withLock {
                if let chunk, !chunk.isEmpty {
                    let remaining = limit - output.bytes.count
                    if remaining > 0 {
                        output.bytes.append(Data(chunk.subdata(in: 0..<min(remaining, chunk.count))))
                    }
                    if chunk.count > remaining {
                        output.truncated = true
                    }
                }
                if error != 0 { output.readFailed = true }
            }
            if done { group.leave() }
        }
    }

    func finish() -> Output {
        channel.close(flags: .stop)
        return lock.withLock { output }
    }
}
