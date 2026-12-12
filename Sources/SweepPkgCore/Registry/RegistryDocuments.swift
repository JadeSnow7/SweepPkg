import Foundation

public struct EnvironmentRegistryDocument: Codable, Sendable {
    public let schemaVersion: Int
    public let kind: String
    public let updatedAt: String
    public var entries: [RegistryEntry]

    init(entries: [RegistryEntry]) {
        schemaVersion = SweepPkgSchema.currentVersion
        kind = "env_registry"
        updatedAt = SweepPkgJSON.timestamp()
        self.entries = entries
    }
}

public struct RegistryEntryReport: Encodable, Sendable {
    public let entry: RegistryEntry
    public let valid: Bool?
    public let reason: String?

    init(_ entry: RegistryEntry, check: Bool = false) {
        self.entry = entry
        reason = check ? entry.invalidReason : nil
        valid = check ? reason == nil : nil
    }

    enum CodingKeys: String, CodingKey { case valid, reason }
    public func encode(to encoder: Encoder) throws {
        try entry.encode(to: encoder)
        var keys = encoder.container(keyedBy: CodingKeys.self)
        try keys.encodeIfPresent(valid, forKey: .valid)
        try keys.encodeIfPresent(reason, forKey: .reason)
    }
}

public struct EnvListDocument: Encodable, Sendable {
    public struct Summary: Encodable, Sendable {
        public let totalCount, environmentCount, workspaceCount: Int
        public let invalidCount: Int?
    }
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "env_list"
    public let generatedAt = SweepPkgJSON.timestamp()
    public let tool = ToolInfo()
    public let registryPath: String
    public let checked: Bool
    public let entries: [RegistryEntryReport]
    public let summary: Summary

    init(registryPath: String, entries: [RegistryEntry], checked: Bool) {
        self.registryPath = registryPath
        self.checked = checked
        self.entries = entries.map { RegistryEntryReport($0, check: checked) }
        let workspaces = entries.filter { $0.kind == .workspace }.count
        summary = Summary(totalCount: entries.count, environmentCount: entries.count - workspaces, workspaceCount: workspaces,
                          invalidCount: checked ? self.entries.filter { $0.valid == false }.count : nil)
    }
}

public struct EnvMutationDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "env_mutation"
    public let generatedAt = SweepPkgJSON.timestamp()
    public let tool = ToolInfo()
    public let registryPath: String
    public let action: String
    public let dryRun: Bool
    public let status: String
    public let affectedEntries: [RegistryEntryReport]
    public let totalEntries: Int
}
