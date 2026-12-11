import Foundation

public enum ReclaimSource: String, Codable, Sendable {
    case packageOrphan = "package_orphan"
    case worktree, artifact, cache
}

public struct ReclaimItem: Encodable, Sendable {
    public let id: String
    public let title: String
    public let source: ReclaimSource
    public let category: DiskCategory
    public let safety: SafetyGrade
    public let sizeBytes: Int64
    public let path: String?
    public let staleDays: Int?
    public let reasons: [String]
    public let suggestedCommand: String?
}

public struct ReclaimSummary: Encodable, Equatable, Sendable {
    public let itemCount: Int
    public let totalBytes: Int64
    public let safeCount: Int
    public let safeBytes: Int64
    public let cautionCount: Int
    public let cautionBytes: Int64

    init(_ items: [ReclaimItem]) {
        itemCount = items.count
        totalBytes = items.reduce(0) { $0 + $1.sizeBytes }
        let safe = items.filter { $0.safety == .safe }
        safeCount = safe.count
        safeBytes = safe.reduce(0) { $0 + $1.sizeBytes }
        cautionCount = itemCount - safeCount
        cautionBytes = totalBytes - safeBytes
    }
}

public struct ReclaimSourceSummary: Encodable, Equatable, Sendable {
    public let source: ReclaimSource
    public let count: Int
    public let totalBytes: Int64
    public let safeBytes: Int64
    public let cautionBytes: Int64
}

public struct ReclaimCategorySummary: Encodable, Equatable, Sendable {
    public let category: DiskCategory
    public let count: Int
    public let totalBytes: Int64
    public let safeBytes: Int64
    public let cautionBytes: Int64
}

public struct ReclaimDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "reclaim"
    public let generatedAt: String
    public let tool = ToolInfo()
    public let scannedRoots: [String]
    public let staleDaysThreshold: Int
    public let minBytes: Int64
    public let summary: ReclaimSummary
    public let bySource: [ReclaimSourceSummary]
    public let byCategory: [ReclaimCategorySummary]
    public let items: [ReclaimItem]
    public let warnings: [String]

    init(now: Date, roots: [String], staleDaysThreshold: Int, minBytes: Int64, items: [ReclaimItem],
         onlySafe: Bool, top: Int, warnings: [String]) {
        generatedAt = SweepPkgJSON.timestamp(now)
        scannedRoots = roots
        self.staleDaysThreshold = staleDaysThreshold
        self.minBytes = minBytes
        self.warnings = Set(warnings).sorted()
        summary = ReclaimSummary(items)
        bySource = Dictionary(grouping: items, by: \.source).map { source, members in
            let s = ReclaimSummary(members)
            return ReclaimSourceSummary(source: source, count: s.itemCount, totalBytes: s.totalBytes,
                                        safeBytes: s.safeBytes, cautionBytes: s.cautionBytes)
        }.sorted { $0.source.rawValue < $1.source.rawValue }
        byCategory = Dictionary(grouping: items, by: \.category).map { category, members in
            let s = ReclaimSummary(members)
            return ReclaimCategorySummary(category: category, count: s.itemCount, totalBytes: s.totalBytes,
                                          safeBytes: s.safeBytes, cautionBytes: s.cautionBytes)
        }.sorted { $0.category.rawValue < $1.category.rawValue }
        let visible = items.filter { !onlySafe || $0.safety == .safe }.sorted {
            if $0.safety != $1.safety { return $0.safety.priority < $1.safety.priority }
            return $0.sizeBytes == $1.sizeBytes ? $0.id < $1.id : $0.sizeBytes > $1.sizeBytes
        }
        self.items = top == 0 ? visible : Array(visible.prefix(top))
    }
}
