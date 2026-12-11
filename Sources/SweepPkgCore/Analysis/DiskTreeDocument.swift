public struct DiskTreeSummary: Encodable, Sendable {
    public let totalPhysicalBytes: Int64
    public let totalLogicalBytes: Int64
    public let reclaimableBytes: Int64
    public let cautionBytes: Int64
    public let fileCount: Int
    public let dirCount: Int
}

public struct DiskCategorySummary: Encodable, Sendable {
    public let category: DiskCategory
    public let physicalBytes: Int64
    public let sharePercent: Double
    public let reclaimableBytes: Int64
    public let cautionBytes: Int64
}

public struct DiskTreeNode: Encodable, Sendable {
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let isCollapsedOther: Bool?
    public let collapsedCount: Int?
    public let category: DiskCategory
    public let fileKind: DiskFileKind?
    public let safety: SafetyGrade
    public let physicalBytes: Int64
    public let logicalBytes: Int64
    public let reclaimableBytes: Int64
    public let cautionBytes: Int64
    public let fileCount: Int
    public let dirCount: Int
    public let lastModifiedAt: String?
    public let children: [Self]?
}

public struct DiskTreeDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "disk"
    public let generatedAt: String
    public let tool = ToolInfo()
    public let targetPath: String
    public let maxDepth: Int
    public let topChildren: Int
    public let minPercent: Double
    public let summary: DiskTreeSummary
    public let byCategory: [DiskCategorySummary]
    public let root: DiskTreeNode
    public let warnings: [String]
}
