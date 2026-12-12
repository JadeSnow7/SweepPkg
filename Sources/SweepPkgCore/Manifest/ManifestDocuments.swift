import Foundation

public enum ManifestSelection: String, Codable, Sendable {
    case explicit, all
}

public struct ManifestEnvironment: Codable, Sendable {
    public let id: String
    public let kind: RegistryKind
    public let path: String
    public let label: String

    func invalidReason(using paths: PathNormalizer) -> String? {
        RegistryEntry(id: id, kind: kind, path: paths.expandManifestPath(path), label: label, addedAt: "").invalidReason
    }
}

public struct ManifestPackage: Codable, Sendable {
    public let provider: String
    public let name: String
    public let version: String
    public let environmentPath: String?
    public let environmentLabel: String?

    static func ordered(_ lhs: Self, _ rhs: Self) -> Bool {
        (lhs.provider, lhs.environmentPath ?? "", lhs.name.lowercased(), lhs.version, lhs.name)
            < (rhs.provider, rhs.environmentPath ?? "", rhs.name.lowercased(), rhs.version, rhs.name)
    }
}

extension PathNormalizer {
    func manifestPath(_ path: String) -> String {
        let value = normalize(path)
        if value == "$HOME" { return "~" }
        return value.hasPrefix("$HOME/") ? "~" + value.dropFirst(5) : value
    }

    func expandManifestPath(_ path: String) -> String {
        path == "~" || path.hasPrefix("~/") ? resolve("$HOME" + path.dropFirst()) : path
    }
}

public struct ManifestDocument: Codable, Sendable {
    public let schemaVersion: Int
    public let kind: String
    public let generatedAt: String
    public let tool: ToolInfo
    public let host: HostInfo
    public let selectionMode: ManifestSelection
    public let environments: [ManifestEnvironment]
    public let packages: [ManifestPackage]
    public let warnings: [String]

    init(selectionMode: ManifestSelection, environments: [ManifestEnvironment], packages: [ManifestPackage], warnings: [String]) {
        schemaVersion = SweepPkgSchema.currentVersion
        kind = "manifest"
        generatedAt = SweepPkgJSON.timestamp()
        tool = ToolInfo()
        host = .current()
        self.selectionMode = selectionMode
        self.environments = environments.sorted { ($0.kind.order, $0.path) < ($1.kind.order, $1.path) }
        self.packages = packages.sorted(by: ManifestPackage.ordered)
        self.warnings = warnings
    }
}

public struct ManifestExportedDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "manifest_exported"
    public let generatedAt = SweepPkgJSON.timestamp()
    public let tool = ToolInfo()
    public let file: String
    public let selectionMode: ManifestSelection
    public let environmentCount: Int
    public let packageCount: Int
    public let warnings: [String]

    public init(file: String, manifest: ManifestDocument) {
        self.file = file
        selectionMode = manifest.selectionMode
        environmentCount = manifest.environments.count
        packageCount = manifest.packages.count
        warnings = manifest.warnings
    }
}

public struct ManifestEnvironmentCheck: Encodable, Sendable {
    public enum Status: String, Encodable, Sendable { case present, missing }
    public let path: String
    public let kind: RegistryKind
    public let label: String
    public let status: Status
    public let reason: String?
}

public struct ManifestItemCheck: Encodable, Sendable {
    public enum Status: String, Encodable, Sendable {
        case satisfied, missing, versionMismatch = "version_mismatch", missingEnvironment = "missing_environment"
    }
    public let provider: String
    public let name: String
    public let version: String
    public let environmentPath: String?
    public let installedVersions: [String]
    public let status: Status
}

public struct ManifestCheckDocument: Encodable, Sendable {
    public struct Summary: Encodable, Sendable {
        public let satisfied: Int
        public let missing: Int
        public let versionMismatch: Int
        public let missingEnvironments: Int
    }
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "manifest_check"
    public let generatedAt = SweepPkgJSON.timestamp()
    public let tool = ToolInfo()
    public let manifestFile: String
    public let summary: Summary
    public let environments: [ManifestEnvironmentCheck]
    public let items: [ManifestItemCheck]
    public let plan: OperationPlanDocument
    public let warnings: [String]
}
