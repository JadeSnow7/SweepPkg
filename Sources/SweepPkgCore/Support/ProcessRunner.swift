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
    public static let operation = Self(maxOutputSize: 10 * 1024 * 1024, timeout: 300)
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
        defer {
            // Corelibs Foundation can retain the handles after the child has exited.
            for stream in [stdout, stderr] {
                stream.fileHandleForReading.closeFile()
                stream.fileHandleForWriting.closeFile()
            }
        }
        process.standardOutput = stdout
        process.standardError = stderr

        let wakeup: ExitWakeup
        do {
            try setNonblocking(stdout.fileHandleForReading.fileDescriptor)
            try setNonblocking(stderr.fileHandleForReading.fileDescriptor)
            wakeup = try ExitWakeup()
        } catch {
            return Self.startFailed
        }
        defer { wakeup.closeDescriptors() }
        process.terminationHandler = { _ in wakeup.notify() }
        do {
            try process.run()
        } catch {
            return Self.startFailed
        }

        let deadline = DispatchTime.now() + config.timeout
        return withExtendedLifetime((stdout, stderr)) {
            var pipes = OutputPipes(stdout: stdout, stderr: stderr, limit: config.maxOutputSize)
            func waitForExit(until end: DispatchTime) -> Bool {
                pipes.drain(until: end, exitDescriptor: wakeup.reader)
                // The child can close both streams before exiting.
                return wakeup.exited.wait(timeout: end) == .success
            }

            let timedOut = !waitForExit(until: deadline) && process.isRunning
            if timedOut {
                process.terminate()
                if !waitForExit(until: .now() + .milliseconds(500)) && process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                    _ = waitForExit(until: .now() + .milliseconds(500))
                }
            }

            // Descendants can retain a writer beyond the lifetime of the direct child.
            if !process.isRunning {
                pipes.drain(until: max(deadline, (wakeup.exitTime ?? .now()) + .milliseconds(500)))
            }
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
                exitCode: timedOut ? nil : status, terminationStatus: status,
                stdout: pipes.stdout.bytes, stderr: pipes.stderr.bytes,
                stdoutTruncated: pipes.stdout.truncated, stderrTruncated: pipes.stderr.truncated,
                outputMayBeIncomplete: timedOut || !pipes.stdout.reachedEOF || !pipes.stderr.reachedEOF,
                reason: reason
            )
        }
    }

    private static let startFailed = CommandResult(
        exitCode: nil, terminationStatus: nil, stdout: Data(), stderr: Data(),
        stdoutTruncated: false, stderrTruncated: false, outputMayBeIncomplete: true, reason: .startFailed
    )
}

private func setNonblocking(_ fd: Int32) throws {
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}

private final class ExitWakeup: @unchecked Sendable {
    let reader: Int32
    private let writer: Int32
    let exited = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var closed = false
    private var notifiedAt: DispatchTime?
    var exitTime: DispatchTime? { lock.withLock { notifiedAt } }

    init() throws {
        var descriptors: [Int32] = [-1, -1]
        guard pipe(&descriptors) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        do {
            for fd in descriptors {
                guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                try setNonblocking(fd)
            }
        } catch {
            for fd in descriptors { close(fd) }
            throw error
        }
        reader = descriptors[0]
        writer = descriptors[1]
    }

    func notify() {
        lock.withLock {
            guard !closed else { return }
            notifiedAt = .now()
            var byte: UInt8 = 1
            // Only this handler writes, once. The byte stays readable until teardown.
            while write(writer, &byte, 1) == -1 && errno == EINTR {}
            exited.signal()
        }
    }

    func closeDescriptors() {
        lock.withLock {
            closed = true
            close(writer)
            close(reader)
        }
    }
}

private struct OutputStreamCapture {
    var descriptor: Int32
    var bytes = Data()
    var truncated = false
    var reachedEOF = false

    mutating func consume(events: Int16, buffer: inout [UInt8], limit: Int) {
        guard events != 0 else { return }
        if events & Int16(POLLNVAL) != 0 {
            descriptor = -1
            return
        }
        let count = read(descriptor, &buffer, buffer.count)
        if count > 0 {
            let retained = min(count, limit - bytes.count)
            bytes.append(contentsOf: buffer.prefix(retained))
            if retained < count { truncated = true }
        } else if count == 0 {
            reachedEOF = true
            descriptor = -1
        } else if errno != EINTR {
            if (errno == EAGAIN || errno == EWOULDBLOCK) && events & Int16(POLLHUP | POLLERR) == 0 {
                return
            }
            descriptor = -1
        }
    }
}

private struct OutputPipes {
    var stdout: OutputStreamCapture
    var stderr: OutputStreamCapture
    let limit: Int
    private var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    init(stdout: Pipe, stderr: Pipe, limit: Int) {
        self.stdout = OutputStreamCapture(descriptor: stdout.fileHandleForReading.fileDescriptor)
        self.stderr = OutputStreamCapture(descriptor: stderr.fileHandleForReading.fileDescriptor)
        self.limit = limit
    }

    mutating func drain(until deadline: DispatchTime, exitDescriptor: Int32 = -1) {
        var fds = [stdout.descriptor, stderr.descriptor, exitDescriptor].map {
            pollfd(fd: $0, events: Int16(POLLIN), revents: 0)
        }
        while stdout.descriptor >= 0 || stderr.descriptor >= 0 {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { return }
            let remaining = deadline.uptimeNanoseconds - now
            let millis = Int32(clamping: (remaining - 1) / 1_000_000 + 1)
            let ready = poll(&fds, nfds_t(fds.count), millis)
            if ready < 0 {
                if errno == EINTR { continue }
                stdout.descriptor = -1
                stderr.descriptor = -1
                return
            }
            // One read per ready stream keeps both writers and the deadline progressing.
            stdout.consume(events: fds[0].revents, buffer: &buffer, limit: limit)
            stderr.consume(events: fds[1].revents, buffer: &buffer, limit: limit)
            fds[0].fd = stdout.descriptor
            fds[1].fd = stderr.descriptor
            if fds[2].revents != 0 { return }
        }
    }
}
