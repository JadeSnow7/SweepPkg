public struct ProviderAvailability: Encodable, Sendable {
    public let id: String
    public let displayName: String
    public let available: Bool
    public let executablePath: String?

    public init(_ provider: any PackageProvider) {
        id = provider.id
        displayName = provider.displayName
        executablePath = provider.executablePath
        available = executablePath != nil
    }
}

public struct ProvidersDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "providers"
    public let generatedAt: String
    public let tool: ToolInfo
    public let providers: [ProviderAvailability]

    public init(generatedAt: String = SweepPkgJSON.timestamp(), tool: ToolInfo = ToolInfo(), providers: [ProviderAvailability]) {
        self.generatedAt = generatedAt
        self.tool = tool
        self.providers = providers
    }
}

public struct ListDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "list"
    public let generatedAt: String
    public let tool: ToolInfo
    public let providers: [ProviderScanRecord]

    public init(generatedAt: String = SweepPkgJSON.timestamp(), tool: ToolInfo = ToolInfo(), providers: [ProviderScanRecord]) {
        self.generatedAt = generatedAt
        self.tool = tool
        self.providers = providers
    }
}

public struct SearchDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "search"
    public let generatedAt: String
    public let tool: ToolInfo
    public let query: String
    public let providers: [ProviderScanRecord]

    public init(
        generatedAt: String = SweepPkgJSON.timestamp(), tool: ToolInfo = ToolInfo(),
        query: String, providers: [ProviderScanRecord]
    ) {
        self.generatedAt = generatedAt
        self.tool = tool
        self.query = query
        let needle = query.lowercased()
        self.providers = providers.map { $0.matchingPackages(containing: needle) }
    }
}

public struct EnvironmentSummaryRecord: Encodable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let kind: EnvironmentKind
    public let executablePath: String
    public let rootPath: String?
    public let status: ProviderScanStatus
    public let complete: Bool
    public let error: String?
    public let warning: String?
    public let scanDurationMs: Int
    public let packageCount: Int

    init(_ result: EnvironmentScanResult) {
        id = result.id
        label = result.label
        kind = result.kind
        executablePath = result.executablePath
        rootPath = result.rootPath
        (status, error) = ProviderScanStatus.fields(result.status)
        complete = status != .failed && result.isComplete
        warning = result.warning
        scanDurationMs = max(0, Int((result.scanDuration * 1000).rounded()))
        packageCount = status == .ok ? result.packages.count : 0
    }
}

public struct ProviderSummaryRecord: Encodable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let status: ProviderScanStatus
    public let complete: Bool
    public let error: String?
    public let warning: String?
    public let executablePath: String?
    public let scanDurationMs: Int
    public let packageCount: Int
    public let environments: [EnvironmentSummaryRecord]

    init(_ result: PackageScanResult) {
        id = result.providerID
        displayName = result.displayName
        (status, error) = ProviderScanStatus.fields(result.status)
        complete = status != .failed && result.isComplete
        warning = result.warning
        executablePath = result.executablePath
        scanDurationMs = max(0, Int((result.scanDuration * 1000).rounded()))
        packageCount = status == .ok ? result.packages.count : 0
        environments = result.environments.map(EnvironmentSummaryRecord.init)
    }
}

public struct ListSummaryDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "list_summary"
    public let generatedAt: String
    public let tool: ToolInfo
    public let totalPackages: Int
    public let providers: [ProviderSummaryRecord]

    public init(results: [PackageScanResult], generatedAt: String = SweepPkgJSON.timestamp(), tool: ToolInfo = ToolInfo()) {
        self.generatedAt = generatedAt
        self.tool = tool
        providers = results.map(ProviderSummaryRecord.init)
        totalPackages = providers.reduce(0) { $0 + $1.packageCount }
    }
}

public struct SnapshotSavedProviderSummary: Encodable, Sendable {
    public let id: String
    public let status: ProviderScanStatus
    public let complete: Bool
    public let packageCount: Int
    public let environmentCount: Int
}

public struct SnapshotSavedDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "snapshot_saved"
    public let generatedAt: String
    public let tool: ToolInfo
    public let file: String
    public let packageCount: Int
    public let providerCount: Int
    public let scope: [String]
    public let providers: [SnapshotSavedProviderSummary]

    public init(snapshot: SnapshotDocument, file: String) {
        generatedAt = snapshot.generatedAt
        tool = snapshot.tool
        self.file = file
        scope = snapshot.scope
        providers = snapshot.providers.map {
            SnapshotSavedProviderSummary(id: $0.id, status: $0.status, complete: $0.complete,
                                         packageCount: $0.packages.count, environmentCount: $0.environments?.count ?? 0)
        }
        providerCount = providers.count
        packageCount = providers.reduce(0) { $0 + $1.packageCount }
    }
}
