import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct LinkExecutor: Sendable {
    private let runner: any CommandRunning
    private let environment: [String: String]

    public init(runner: any CommandRunning = ProcessRunner(config: .operation),
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.runner = runner
        self.environment = ToolLocator.packageFinderEnvironment(from: environment)
    }

    public func apply(_ plan: OperationPlanDocument, force: Bool = false) async -> OperationReceiptDocument {
        let switching = plan.command == "link switch"
        let switchBlocked = switching && !force && plan.summary.blockedSteps > 0
        var results = [OperationStepResult]()
        var failed = false
        for step in plan.steps {
            let result: OperationStepResult
            if !force && step.safety == .blocked {
                result = .init(stepId: step.stepId, status: .blocked, exitCode: nil, durationMs: 0, stdoutSummary: nil,
                               stderrSummary: step.reasons.joined(separator: ". ") + ". Re-run with --force to override.")
            } else if switchBlocked || (switching && failed) {
                result = .init(stepId: step.stepId, status: .skipped, exitCode: nil, durationMs: 0, stdoutSummary: nil,
                               stderrSummary: "Switch requires all unlink and link steps to proceed.")
            } else {
                result = await execute(step, force: force)
            }
            if result.status == .failed { failed = true }
            results.append(result)
        }
        let status: OperationReceiptDocument.Status
        if results.allSatisfy({ $0.status == .succeeded }) { status = .succeeded }
        else if results.contains(where: { $0.status == .succeeded }) { status = .partial }
        else { status = failed ? .failed : .blocked }
        return .init(plan: plan, status: status, results: results)
    }

    private func execute(_ step: OperationStep, force: Bool) async -> OperationStepResult {
        let start = DispatchTime.now().uptimeNanoseconds
        func result(_ status: OperationStepResult.Status, _ code: Int32? = nil, stdout: String? = nil, stderr: String? = nil) -> OperationStepResult {
            .init(stepId: step.stepId, status: status, exitCode: code,
                  durationMs: Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000), stdoutSummary: stdout, stderrSummary: stderr)
        }
        if let executable = step.executable, let arguments = step.arguments {
            return await runner.runStep(step.stepId, executable: executable, arguments: arguments, environment: environment)
        }
        do {
            guard !LinkFileSystem.protectsShellConfig(step.target) else { throw LinkError("Preserving shell configuration: \(step.target)") }
            guard let old = step.arguments?.first else { throw LinkError("Missing planned symlink target.") }
            let url = URL(fileURLWithPath: step.target)
            let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard parent >= 0 else { throw LinkFileSystem.failure("open parent of", step.target) }
            defer { close(parent) }
            var info = stat()
            guard fstat(parent, &info) == 0, FileIdentity(info) == step.parentIdentity else {
                throw LinkError("Parent directory changed: \(step.target)")
            }
            switch step.action {
            case "remove_broken_symlink":
                try Self.removeBroken(url, parent: parent, expected: old)
            case "relink_symlink":
                guard let args = step.arguments, args.count == 2 else { throw LinkError("Missing relink destination.") }
                try Self.replace(url.lastPathComponent, parent: parent, expected: old, destination: args[1], permitMissing: force || step.safety == .caution)
            default: throw LinkError("Unsupported link action: \(step.action)")
            }
            return result(.succeeded, 0)
        } catch { return result(.failed, 1, stderr: error.localizedDescription) }
    }

    private static func removeBroken(_ url: URL, parent: Int32, expected: String) throws {
        let name = url.lastPathComponent
        guard LinkFileSystem.isBroken(name, in: parent), try LinkFileSystem.rawTarget(name, in: parent) == expected else {
            throw LinkError("Path is no longer the planned broken symlink: \(url.path)")
        }
        // Isolate the entry before unlinking: another process could replace the name after lstat.
        let staging = ".sweep-repair." + UUID().uuidString
        guard mkdirat(parent, staging, 0o700) == 0 else { throw LinkFileSystem.failure("mkdir", staging) }
        defer { _ = unlinkat(parent, staging, AT_REMOVEDIR) }
        let fd = openat(parent, staging, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw LinkFileSystem.failure("open", staging) }
        defer { close(fd) }
        guard renameat(parent, name, fd, "entry") == 0 else { throw LinkFileSystem.failure("rename", url.path) }
        do {
            let raw = try LinkFileSystem.rawTarget("entry", in: fd)
            var info = stat()
            // A relative target still needs to be checked in its original directory.
            guard raw == expected, fstatat(fd, "entry", &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFLNK,
                  fstatat(parent, raw, &info, 0) != 0 else { throw LinkError("Symlink or its destination changed: \(url.path)") }
            guard unlinkat(fd, "entry", 0) == 0 else { throw LinkFileSystem.failure("unlink", url.path) }
        } catch {
            // linkat without AT_SYMLINK_FOLLOW restores the entry without clobbering a concurrent arrival.
            guard linkat(fd, "entry", parent, name, 0) == 0 else {
                let preserved = url.deletingLastPathComponent().appendingPathComponent(staging + "/entry")
                throw LinkError("\(error.localizedDescription) Entry preserved at \(preserved.path); cannot restore \(url.path): \(String(cString: strerror(errno)))")
            }
            guard unlinkat(fd, "entry", 0) == 0 else { throw LinkFileSystem.failure("unlink restored entry in", staging) }
            throw error
        }
    }

    private static func replace(_ name: String, parent: Int32, expected: String, destination: String, permitMissing: Bool) throws {
        let temp = ".sweep-relink." + UUID().uuidString
        guard symlinkat(destination, parent, temp) == 0 else { throw LinkFileSystem.failure("symlink", temp) }
        do {
            guard try LinkFileSystem.rawTarget(name, in: parent) == expected else { throw LinkError("Symlink target changed: \(name)") }
            guard permitMissing || FileManager.default.fileExists(atPath: destination) else { throw LinkError("New symlink target does not exist") }
            guard renameat(parent, temp, parent, name) == 0 else { throw LinkFileSystem.failure("rename", name) }
        } catch {
            guard unlinkat(parent, temp, 0) == 0 else {
                throw LinkError("\(error.localizedDescription) \(LinkFileSystem.failure("unlink", temp).message)")
            }
            throw error
        }
    }
}
