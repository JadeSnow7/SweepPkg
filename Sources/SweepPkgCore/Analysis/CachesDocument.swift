public struct CacheEntry: Encodable, Sendable {
    public let id: String
    public let name: String
    public let ecosystem: String
    public let category: DiskCategory
    public let path: String
    public let exists: Bool
    public let sizeBytes: Int64
    public let fileCount: Int
    public let lastModifiedAt: String?
    public let safety: SafetyGrade
    public let reasons: [String]
    public let suggestedCommand: String
}

public struct CacheCategorySummary: Encodable, Sendable {
    public let category: DiskCategory
    public internal(set) var count = 0
    public internal(set) var totalBytes: Int64 = 0
    public internal(set) var safeBytes: Int64 = 0
    public internal(set) var cautionBytes: Int64 = 0
}

public struct CachesSummary: Encodable, Sendable {
    public let entryCount: Int
    public let totalBytes: Int64
    public let safeCount: Int
    public let safeBytes: Int64
    public let cautionCount: Int
    public let cautionBytes: Int64
}

public struct CachesDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "caches"
    public let generatedAt: String
    public let tool = ToolInfo()
    public let categoryFilter: CacheFilter
    public let summary: CachesSummary
    public let byCategory: [CacheCategorySummary]
    public let entries: [CacheEntry]
    public let warnings: [String]
}
