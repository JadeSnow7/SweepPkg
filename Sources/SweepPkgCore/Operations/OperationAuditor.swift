import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct OperationAuditor: Sendable {
    public let directory: URL
    private let retention: Int
    let snapshot: @Sendable () async throws -> SnapshotDocument

    public init(environment: [String: String] = ProcessInfo.processInfo.environment, homeDir: URL? = nil,
                directory: URL? = nil, retention: Int = 30,
                snapshot: @escaping @Sendable () async throws -> SnapshotDocument) {
        precondition(retention > 0)
        let home = homeDir ?? environment["HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
        let xdg = environment["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        let state = environment["SWEEP_PKG_STATE_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        self.directory = directory ?? (state ?? (xdg ?? home.appendingPathComponent(".local/state"))
            .appendingPathComponent("sweep-pkg")).appendingPathComponent("audit")
        self.retention = retention
        self.snapshot = snapshot
    }

    func begin(operationId: String) async throws -> (URL, SnapshotDocument) {
        let before = try await snapshot()
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let timestamp = Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let run = directory.appendingPathComponent(timestamp + "-" + operationId)
        try fm.createDirectory(at: run, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try SnapshotStore.save(before, to: run.appendingPathComponent("before.json"))
        return (run, before)
    }

    func finish(run: URL, before: SnapshotDocument) async throws -> OperationAudit {
        let after = try await snapshot()
        let beforeFile = run.appendingPathComponent("before.json"), afterFile = run.appendingPathComponent("after.json")
        try SnapshotStore.save(after, to: afterFile)
        let diff = SnapshotDiffer.compare(before: before, after: after, beforeFile: beforeFile.path, afterFile: afterFile.path)
        return .init(auditDir: run.path, beforeSnapshot: beforeFile.path, afterSnapshot: afterFile.path,
                     receiptFile: run.appendingPathComponent("receipt.json").path, diffSummary: diff.summary)
    }

    func save(_ receipt: OperationReceiptDocument, in run: URL) throws {
        // Serialize completion and rotation across CLI processes. In-progress audits have no receipt.
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try SweepPkgJSON.encode(receipt).write(to: run.appendingPathComponent("receipt.json"), options: .atomic)
        let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let completed = entries.compactMap { entry -> (url: URL, completedAt: Date)? in
            let name = entry.lastPathComponent
            guard name.count > 37, UUID(uuidString: String(name.suffix(36))) != nil,
                  name.dropLast(36).last == "-" else { return nil }
            let timestamp = String(name.dropLast(37))
            guard (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp)) != nil,
                  fileInfo(entry.path).map({ $0.st_mode & S_IFMT }) == S_IFDIR,
                  let info = fileInfo(entry.appendingPathComponent("receipt.json").path),
                  info.st_mode & S_IFMT == S_IFREG else { return nil }
            return (entry, modificationDate(info))
        }.sorted { ($0.completedAt, $0.url.lastPathComponent) > ($1.completedAt, $1.url.lastPathComponent) }
        for old in completed.dropFirst(retention) { try FileManager.default.removeItem(at: old.url) }
    }
}
