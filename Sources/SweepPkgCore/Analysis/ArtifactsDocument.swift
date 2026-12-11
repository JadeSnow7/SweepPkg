import Foundation

public struct ArtifactRecord: Encodable, Sendable {
    public let id: String
    public let kind: String
    public let displayName: String
    public let category = DiskCategory.buildArtifact
    public let projectPath: String
    public let projectName: String
    public let path: String
    public let sizeBytes: Int64
    public let fileCount: Int
    public let lastModifiedAt: String
    public let staleDays: Int
    public let safety: SafetyGrade
    public let reasons: [String]
    public let suggestedCommand: String
}

public struct ArtifactKindSummary: Encodable, Sendable {
    public let kind: String
    public let displayName: String
    public let count: Int
    public let totalBytes: Int64
}

public struct ArtifactsSummary: Encodable, Sendable {
    public let artifactCount: Int
    public let projectCount: Int
    public let totalBytes: Int64
    public let safeCount: Int
    public let safeBytes: Int64
    public let cautionCount: Int
    public let cautionBytes: Int64
}

public struct ArtifactsDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "artifacts"
    public let generatedAt: String
    public let tool = ToolInfo()
    public let scannedRoots: [String]
    public let staleDaysThreshold: Int
    public let minBytes: Int64
    public let summary: ArtifactsSummary
    public let byKind: [ArtifactKindSummary]
    public let artifacts: [ArtifactRecord]
    public let warnings: [String]
}
