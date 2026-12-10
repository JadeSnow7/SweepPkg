public struct PackageIdentity: Hashable, Codable, Sendable {
    public let ecosystemId: String
    public let scope: String?
    public let name: String
    public let version: ResolvedVersion
    public let instanceFingerprint: String?

    enum CodingKeys: String, CodingKey {
        case ecosystemId = "ecosystem"
        case scope, name, version
        case instanceFingerprint = "fingerprint"
    }

    public init(
        ecosystemId: String, scope: String? = nil, name: String, version: ResolvedVersion,
        instanceFingerprint: String? = nil
    ) {
        self.ecosystemId = ecosystemId
        self.scope = scope
        self.name = name
        self.version = version
        self.instanceFingerprint = instanceFingerprint
    }

    public static func make(
        providerID: String, name: String, version: String, normalizedPath: String, arch: String
    ) -> Self {
        var scope: String?
        var packageName = name
        if providerID == "npm", name.hasPrefix("@"), let slash = name.firstIndex(of: "/") {
            let candidateScope = name[..<slash]
            let candidateName = name[name.index(after: slash)...]
            if candidateScope.count > 1, !candidateName.isEmpty, !candidateName.contains("/") {
                scope = String(candidateScope)
                packageName = String(candidateName)
            }
        }
        return Self(
            ecosystemId: providerID, scope: scope, name: packageName, version: .exact(version),
            instanceFingerprint: computeFingerprint(normalizedPath: normalizedPath, arch: arch)
        )
    }

    public var logicalKey: String {
        [ecosystemId, scope ?? "", name, version.normalized].map(Self.escape).joined(separator: "::")
    }

    public var canonicalKey: String {
        guard let instanceFingerprint else { return logicalKey }
        return "\(logicalKey)#\(instanceFingerprint)"
    }

    public static func computeFingerprint(normalizedPath: String, arch: String) -> String {
        SHA256Hasher.hexPrefix("\(normalizedPath)|\(arch)", byteCount: 8)
    }

    private static func escape(_ value: String) -> String {
        let hex = Array("0123456789ABCDEF".utf8)
        var encoded = [UInt8]()
        for byte in value.utf8 {
            switch byte {
            case 65...90, 97...122, 48...57, 45, 95, 46: // A-Z, a-z, 0-9, -, _, .
                encoded.append(byte)
            default:
                encoded.append(UInt8(ascii: "%"))
                encoded.append(hex[Int(byte >> 4)])
                encoded.append(hex[Int(byte & 15)])
            }
        }
        return String(decoding: encoded, as: UTF8.self)
    }
}

public enum ResolvedVersion: Hashable, Codable, Sendable {
    case exact(String)
    case unknown

    public var normalized: String {
        switch self {
        case .exact(let value): return value
        case .unknown: return "unknown"
        }
    }

    public var isKnown: Bool {
        if case .unknown = self { return false }
        return true
    }

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = value == "unknown" ? .unknown : .exact(value)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(normalized)
    }
}

public struct PackageRef: Hashable, Codable, Sendable {
    public let ecosystemId: String
    public let scope: String?
    public let name: String

    public init(ecosystemId: String, scope: String? = nil, name: String) {
        self.ecosystemId = ecosystemId
        self.scope = scope
        self.name = name
    }

    public init(from identity: PackageIdentity) {
        self.init(ecosystemId: identity.ecosystemId, scope: identity.scope, name: identity.name)
    }

    public var key: String {
        ecosystemId + "::" + (scope.map { $0 + "/" } ?? "") + name
    }
}

public enum EnvironmentID {
    public static func make(kind: EnvironmentKind, normalizedRootPath: String, arch: String) -> String {
        let fingerprint = SHA256Hasher.hexPrefix("\(normalizedRootPath)|\(arch)", byteCount: 4)
        return "\(kind.rawValue):\(fingerprint)"
    }
}
