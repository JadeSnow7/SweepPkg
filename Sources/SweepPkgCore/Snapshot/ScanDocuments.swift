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
