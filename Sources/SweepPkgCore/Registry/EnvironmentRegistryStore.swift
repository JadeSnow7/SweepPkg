import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public enum RegistryError: LocalizedError {
    case unreadable(String, String), unwritable(String, String), invalidDocument(String)
    case unsupportedVersion(String, Int), invalidPath(String), noMatch(String)

    public var errorDescription: String? {
        switch self {
        case let .unreadable(path, why): "Cannot read registry at '\(path)': \(why). Check read permissions."
        case let .unwritable(path, why): "Cannot write registry at '\(path)': \(why). Check directory permissions."
        case let .invalidDocument(path): "Invalid registry at '\(path)'. Check its JSON or restore a backup."
        case let .unsupportedVersion(path, version): "Registry at '\(path)' uses schema \(version). Upgrade sweep-pkg to read it."
        case let .invalidPath(message): message
        case let .noMatch(key): "No registry entry matches '\(key)'. Use 'env list' to see registered IDs and paths."
        }
    }
}

public struct EnvironmentRegistryStore: Sendable {
    public let fileURL: URL

    public init(environment: [String: String] = ProcessInfo.processInfo.environment,
                homeDir: URL = FileManager.default.homeDirectoryForCurrentUser, fileURL: URL? = nil) {
        if let fileURL { self.fileURL = fileURL }
        else if let path = environment["SWEEP_PKG_REGISTRY_PATH"], !path.isEmpty {
            self.fileURL = URL(fileURLWithPath: path)
        } else {
            let config = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            self.fileURL = (config ?? homeDir.appendingPathComponent(".config")).appendingPathComponent("sweep-pkg/registry.json")
        }
    }

    public func load() throws -> EnvironmentRegistryDocument {
        let data: Data
        do { data = try Data(contentsOf: fileURL) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return .init(entries: []) }
        catch { throw RegistryError.unreadable(fileURL.path, error.localizedDescription) }
        struct Header: Decodable { let schemaVersion: Int }
        let decoder = JSONDecoder()
        do {
            let version = try decoder.decode(Header.self, from: data).schemaVersion
            guard version <= SweepPkgSchema.currentVersion else { throw RegistryError.unsupportedVersion(fileURL.path, version) }
            var document = try decoder.decode(EnvironmentRegistryDocument.self, from: data)
            guard document.kind == "env_registry", document.entries.allSatisfy({ $0.path.hasPrefix("/") && !$0.path.utf8.contains(0) }) else {
                throw RegistryError.invalidDocument(fileURL.path)
            }
            document.entries = sorted(document.entries)
            return document
        } catch let error as RegistryError { throw error }
        catch { throw RegistryError.invalidDocument(fileURL.path) }
    }

    private func sorted(_ entries: [RegistryEntry]) -> [RegistryEntry] {
        entries.sorted { ($0.kind.order, $0.path) < ($1.kind.order, $1.path) }
    }

    public func list(kind: RegistryKind? = nil, check: Bool = false) throws -> EnvListDocument {
        let entries = try load().entries.filter { kind == nil || $0.kind == kind }
        return EnvListDocument(registryPath: fileURL.path, entries: entries, checked: check)
    }

    // Lock the stable parent directory: rename replaces the registry file's inode on each write.
    private func withWriteLock<T>(_ work: () throws -> T) throws -> T {
        let parent = fileURL.deletingLastPathComponent()
        do { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
        catch { throw RegistryError.unwritable(fileURL.path, error.localizedDescription) }
        let fd = open(parent.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
        guard fd >= 0 else { throw posixFailure() }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw posixFailure() }
        return try work()
    }

    private func posixFailure() -> RegistryError {
        .unwritable(fileURL.path, String(cString: strerror(errno)))
    }

    private func save(_ entries: [RegistryEntry]) throws {
        let temporary = fileURL.deletingLastPathComponent().appendingPathComponent(fileURL.lastPathComponent + ".tmp." + UUID().uuidString)
        do {
            try SweepPkgJSON.encode(EnvironmentRegistryDocument(entries: sorted(entries))).write(to: temporary)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw RegistryError.unwritable(fileURL.path, error.localizedDescription)
        }
        guard rename(temporary.path, fileURL.path) == 0 else {
            let error = posixFailure()
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    public func add(path: String, kind: RegistryKind? = nil, label: String? = nil) throws -> EnvMutationDocument {
        let entry = try RegistryEntry.resolve(path: path, kind: kind, label: label)
        return try withWriteLock {
            var entries = try load().entries
            let index = entries.firstIndex { $0.kind == entry.kind && $0.path == entry.path }
            let affected: RegistryEntry
            let status: String
            if let index {
                if let label, label != entries[index].label {
                    entries[index].label = label
                    try save(entries)
                    status = "updated"
                } else { status = "unchanged" }
                affected = entries[index]
            } else {
                entries.append(entry)
                try save(entries)
                affected = entry
                status = "added"
            }
            return .init(registryPath: fileURL.path, action: "add", dryRun: false, status: status,
                         affectedEntries: [RegistryEntryReport(affected)], totalEntries: entries.count)
        }
    }

    public func remove(_ key: String) throws -> EnvMutationDocument {
        try withWriteLock {
            var entries = try load().entries
            guard !key.isEmpty else { throw RegistryError.noMatch(key) }
            let path = RegistryEntry.normalize(key).path
            let matchByID = entries.contains { $0.id == key }
            func matches(_ entry: RegistryEntry) -> Bool { matchByID ? entry.id == key : entry.path == path }
            let affected = entries.filter(matches)
            guard !affected.isEmpty else { throw RegistryError.noMatch(key) }
            entries.removeAll(where: matches)
            try save(entries)
            return .init(registryPath: fileURL.path, action: "remove", dryRun: false, status: "removed",
                         affectedEntries: affected.map { RegistryEntryReport($0) }, totalEntries: entries.count)
        }
    }

    public func prune(apply: Bool = false) throws -> EnvMutationDocument {
        func plan() throws -> EnvMutationDocument {
            let entries = try load().entries
            var remaining: [RegistryEntry] = []
            var affected: [RegistryEntryReport] = []
            for entry in entries {
                let row = RegistryEntryReport(entry, check: true)
                if row.valid == true { remaining.append(entry) }
                else { affected.append(row) }
            }
            if apply && !affected.isEmpty { try save(remaining) }
            return .init(registryPath: fileURL.path, action: "prune", dryRun: !apply, status: apply ? "pruned" : "dry_run",
                         affectedEntries: affected, totalEntries: apply ? remaining.count : entries.count)
        }
        return try apply ? withWriteLock(plan) : plan()
    }
}
