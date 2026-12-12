import Foundation

public enum RegistryKind: String, Codable, CaseIterable, Sendable {
    case python, node, workspace

    var order: Int {
        switch self {
        case .python: 0
        case .node: 1
        case .workspace: 2
        }
    }
}

public struct RegistryEntry: Codable, Sendable, Equatable {
    public let id: String
    public let kind: RegistryKind
    public let path: String
    public var label: String
    public let addedAt: String

    static func normalize(_ path: String) -> URL {
        URL(fileURLWithPath: path).absoluteURL.standardized
    }

    private static func directory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    private static func executable(_ url: URL) -> Bool {
        ToolLocator.isExecutableFile(url.path)
    }

    private static func matchesExecutable(_ url: URL, kind: RegistryKind) -> Bool {
        let name = url.lastPathComponent
        let matches = kind == .python ? name == "python3" || isVersionedPython(name) : name == "npm"
        return matches && executable(url)
    }

    public var invalidReason: String? {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return "Path does not exist" }
        if kind == .workspace { return Self.directory(url) ? nil : "Path is not a directory" }
        let suffix = kind == .python ? "bin/python3" : "bin/npm"
        if Self.matchesExecutable(url, kind: kind) || Self.executable(url.appendingPathComponent(suffix)) { return nil }
        return "Executable \(suffix) not found"
    }

    static func resolve(path: String, kind requested: RegistryKind?, label: String?) throws -> Self {
        guard !path.isEmpty, !path.utf8.contains(0) else { throw RegistryError.invalidPath("Provide a nonempty path.") }
        let url = normalize(path)
        let fm = FileManager.default
        let isDirectory = directory(url)
        func pythonRoot(_ dir: URL) -> Bool {
            fm.fileExists(atPath: dir.appendingPathComponent("pyvenv.cfg").path)
        }
        var target = url
        let kind: RegistryKind
        if requested == .workspace && isDirectory {
            kind = .workspace
        } else if (requested == nil || requested == .python) && matchesExecutable(url, kind: .python) {
            kind = .python
            let root = url.deletingLastPathComponent().deletingLastPathComponent()
            if pythonRoot(root) { target = root }
        } else if (requested == nil || requested == .python) && isDirectory
                    && (pythonRoot(url) || executable(url.appendingPathComponent("bin/python3"))) {
            kind = .python
        } else if (requested == nil || requested == .node)
                    && (matchesExecutable(url, kind: .node) || executable(url.appendingPathComponent("bin/npm"))) {
            kind = .node
        } else if (requested == nil || requested == .python) && isDirectory,
                  let nested = [".venv", "venv"].map({ url.appendingPathComponent($0) }).first(where: {
                      pythonRoot($0) && executable($0.appendingPathComponent("bin/python3"))
                  }) {
            target = nested
            kind = .python
        } else if requested == nil && isDirectory {
            kind = .workspace
        } else {
            throw RegistryError.invalidPath("Cannot register '\(url.path)' as \(requested?.rawValue ?? "an environment or workspace"). Check the path and kind.")
        }
        let prefix = kind == .workspace ? "ws:" : "env:"
        let id = prefix + SHA256Hasher.hexPrefix("\(kind.rawValue):\(target.path)", byteCount: 4)
        let name = target.lastPathComponent
        let defaultLabel = kind == .python && pythonRoot(target)
            ? target.deletingLastPathComponent().lastPathComponent + "/" + name : name
        let entry = Self(id: id, kind: kind, path: target.path, label: label ?? defaultLabel, addedAt: SweepPkgJSON.timestamp())
        if requested != nil, let reason = entry.invalidReason {
            throw RegistryError.invalidPath("\(target.path): \(reason)")
        }
        return entry
    }
}
