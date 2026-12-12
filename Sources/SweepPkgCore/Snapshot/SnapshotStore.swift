import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public enum SnapshotError: LocalizedError, Equatable, Sendable {
    case cannotRead(file: String, detail: String)
    case cannotWrite(file: String, detail: String)
    case invalidDocument(file: String, detail: String)
    case unsupportedSchemaVersion(found: Int, supported: Int)
    case unexpectedKind(found: String)

    public var errorDescription: String? {
        switch self {
        case let .cannotRead(file, detail): "Cannot read snapshot at \(file): \(detail)"
        case let .cannotWrite(file, detail): "Cannot write snapshot at \(file): \(detail)"
        case let .invalidDocument(file, detail): "Invalid snapshot JSON at \(file): \(detail)"
        case let .unsupportedSchemaVersion(found, supported):
            "Unsupported snapshot schema version \(found) (supported: \(supported))"
        case let .unexpectedKind(found): "Expected document kind 'snapshot', found '\(found)'"
        }
    }
}

// Create the temporary file exclusively in the destination directory so rename is atomic.
func writeJSONAtomically(_ value: some Encodable, to url: URL) throws {
    let temp = url.deletingLastPathComponent().appendingPathComponent(".sweep-pkg-\(UUID().uuidString).tmp")
    let data = try SweepPkgJSON.encode(value)
    let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600))
    guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    do {
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard rename(temp.path, url.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    } catch {
        try FileManager.default.removeItem(at: temp)
        throw error
    }
}

public enum SnapshotStore {
    public static func save(_ snapshot: SnapshotDocument, to url: URL) throws {
        do {
            try writeJSONAtomically(snapshot, to: url)
        } catch {
            throw SnapshotError.cannotWrite(file: url.path, detail: error.localizedDescription)
        }
    }

    public static func load(from url: URL) throws -> SnapshotDocument {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw SnapshotError.cannotRead(file: url.path, detail: error.localizedDescription)
        }
        do {
            try StrictJSON.validateTokens(in: data)
            return try JSONDecoder().decode(SnapshotDocument.self, from: data)
        } catch let error as SnapshotError {
            throw error
        } catch {
            throw SnapshotError.invalidDocument(file: url.path, detail: String(describing: error))
        }
    }
}
