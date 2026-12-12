public struct PathExecutable: Encodable, Sendable {
    public let path: String
    public let realPath: String
    public let ecosystem: String
}

public struct ShadowingIssue: Encodable, Sendable {
    public let command: String
    public let active: PathExecutable
    public let shadowed: [PathExecutable]
}

public struct UnlinkedFormula: Encodable, Sendable {
    public let name: String
}

public struct BrokenSymlinkIssue: Encodable, Sendable {
    public let path: String
    public let rawTarget: String
    public let source: String
}

public struct LinkCheckSummary: Encodable, Sendable {
    public let shadowingCount: Int
    public let unlinkedFormulaCount: Int
    public let brokenSymlinkCount: Int
}

public struct LinkCheckDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "link_check"
    public let generatedAt = SweepPkgJSON.timestamp()
    public let tool = ToolInfo()
    public let summary: LinkCheckSummary
    public let shadowing: [ShadowingIssue]
    public let unlinkedFormulae: [UnlinkedFormula]
    public let brokenSymlinks: [BrokenSymlinkIssue]
    public let warnings: [String]
}
