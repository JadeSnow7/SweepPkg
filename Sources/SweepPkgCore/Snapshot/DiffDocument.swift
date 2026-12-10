public struct SnapshotReference: Encodable, Equatable, Sendable {
    public let file: String
    public let generatedAt: String
}

public struct PackageChange: Encodable, Equatable, Sendable {
    public enum Kind: String, Encodable, Sendable {
        case added, removed, changed
    }

    public let kind: Kind
    public let provider: String
    public private(set) var environment: String? = nil
    public let name: String
    public let before: [String]
    public let after: [String]
}

public struct IncomparableProvider: Encodable, Equatable, Sendable {
    public enum Reason: String, Encodable, Sendable {
        case notInScope = "not_in_scope"
        case scanFailed = "scan_failed"
        case incomplete
        case availabilityChanged = "availability_changed"
        case executableChanged = "executable_changed"
    }

    public enum Side: String, Encodable, Sendable {
        case before, after, both
    }

    public let provider: String
    public private(set) var environment: String? = nil
    public let reason: Reason
    public let side: Side
    public let detail: String?
}

public struct DiffSummary: Encodable, Equatable, Sendable {
    public let added: Int
    public let removed: Int
    public let changed: Int
    public let incomparable: Int
}

public struct DependencyChange: Codable, Equatable, Sendable {
    public let provider: String
    public let environment: String?
    public let name: String
    public let added: [String]
    public let removed: [String]
}

public struct DiffDocument: Encodable, Equatable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "diff"
    public let generatedAt: String
    public let tool: ToolInfo
    public let before: SnapshotReference
    public let after: SnapshotReference
    public let summary: DiffSummary
    public let changes: [PackageChange]
    public let incomparable: [IncomparableProvider]
    public let dependencyChanges: [DependencyChange]?

    init(
        generatedAt: String, tool: ToolInfo, before: SnapshotReference, after: SnapshotReference,
        summary: DiffSummary, changes: [PackageChange], incomparable: [IncomparableProvider],
        dependencyChanges: [DependencyChange]? = nil
    ) {
        self.generatedAt = generatedAt
        self.tool = tool
        self.before = before
        self.after = after
        self.summary = summary
        self.changes = changes
        self.incomparable = incomparable
        self.dependencyChanges = dependencyChanges?.isEmpty == true ? nil : dependencyChanges
    }
}
