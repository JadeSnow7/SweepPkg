import Foundation

public struct PathNormalizer: Sendable {
    public let homeDir: String
    public let brewPrefix: String?
    private let prefixes: [(path: String, token: String)]

    public init(homeDir: String = ProcessInfo.processInfo.environment["HOME"] ?? "", brewPrefix: String? = nil) {
        self.homeDir = Self.standardize(homeDir)
        self.brewPrefix = brewPrefix.map(Self.standardize)
        var entries = [(path: String, token: String)]()
        if let brew = self.brewPrefix, !brew.isEmpty { entries.append((brew, "$HOMEBREW_PREFIX")) }
        if !self.homeDir.isEmpty { entries.append((self.homeDir, "$HOME")) }
        prefixes = entries.sorted { $0.path.utf8.count > $1.path.utf8.count }
    }

    // Work lexically: resolving symlinks here would make an identity depend on the local filesystem.
    private static func standardize(_ path: String) -> String {
        guard path.utf8.first == UInt8(ascii: "/") else { return path }
        var components = [String]()
        for bytes in path.utf8.split(separator: UInt8(ascii: "/")) {
            let component = String(decoding: bytes, as: UTF8.self)
            switch component {
            case ".": continue
            case "..": _ = components.popLast()
            default: components.append(component)
            }
        }
        return "/" + components.joined(separator: "/")
    }

    private static func replacingPrefix(_ prefix: String, in path: String, with replacement: String) -> String? {
        guard path.utf8.starts(with: prefix.utf8) else { return nil }
        let suffix = path.utf8.dropFirst(prefix.utf8.count)
        if suffix.isEmpty { return replacement }
        if prefix == "/" { return replacement + "/" + String(decoding: suffix, as: UTF8.self) }
        guard suffix.first == UInt8(ascii: "/") else { return nil }
        return (replacement == "/" ? "" : replacement) + String(decoding: suffix, as: UTF8.self)
    }

    public func normalize(_ path: String) -> String {
        let path = Self.standardize(path)
        for (prefix, token) in prefixes {
            if let result = Self.replacingPrefix(prefix, in: path, with: token) { return result }
        }
        return path
    }

    public func resolve(_ normalized: String) -> String {
        for (prefix, token) in prefixes {
            if let path = Self.replacingPrefix(token, in: normalized, with: prefix) {
                return Self.standardize(path)
            }
        }
        return Self.standardize(normalized)
    }
}

public struct PortablePath: Hashable, Codable, Sendable {
    public let normalized: String

    public init(_ absolutePath: String, normalizer: PathNormalizer) {
        normalized = normalizer.normalize(absolutePath)
    }

    public init(normalized: String) {
        self.normalized = normalized
    }

    public func resolve(with normalizer: PathNormalizer) -> String {
        normalizer.resolve(normalized)
    }
}

public struct FingerprintContext: Sendable {
    public let portablePath: PortablePath
    public let arch: String

    public init(portablePath: PortablePath, arch: String = HostInfo.current().arch) {
        self.portablePath = portablePath
        self.arch = arch
    }

    public func computeFingerprint() -> String {
        PackageIdentity.computeFingerprint(normalizedPath: portablePath.normalized, arch: arch)
    }
}
