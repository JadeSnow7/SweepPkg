public struct DepsSummary: Encodable, Equatable, Sendable {
    public let totalPackages: Int
    public let totalEdges: Int
    public let leafCount: Int
}

public struct DepsMatchRecord: Encodable, Equatable, Sendable {
    public let provider: String
    public let environment: String?
    public let environmentLabel: String?
    public let name: String
    public let version: String
    public let instanceId: String
    public let installedOnRequest: Bool?
    public let directDependencies: [String]
    public let transitiveDependencies: [String]
    public let unresolvedDependencies: [String]
    public let directDependents: [String]
    public let directDependentCount: Int
    public let transitiveDependents: [String]
    public let transitiveDependentCount: Int
    public let isSafeToRemove: Bool
}

public struct DepsLeafRecord: Encodable, Equatable, Sendable {
    public let provider: String
    public let environment: String?
    public let environmentLabel: String?
    public let name: String
    public let version: String
    public let instanceId: String
    public let installedOnRequest: Bool?
    public let directDependencies: [String]
}

public struct DepsDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "deps"
    public let generatedAt: String
    public let tool: ToolInfo
    public let query: String?
    public let summary: DepsSummary
    public let warnings: [String]
    public let matches: [DepsMatchRecord]?
    public let leaves: [DepsLeafRecord]?

    public init(
        graph: DependencyGraph, query: String? = nil, warnings: [String] = [],
        generatedAt: String = SweepPkgJSON.timestamp(), tool: ToolInfo = ToolInfo()
    ) {
        self.generatedAt = generatedAt
        self.tool = tool
        self.query = query
        self.warnings = warnings
        let leafNodes = graph.leaves()
        summary = DepsSummary(totalPackages: graph.nodes.count, totalEdges: graph.edgeCount, leafCount: leafNodes.count)

        func names(_ nodes: [DependencyNode]) -> [String] {
            Set(nodes.map(\.name)).sorted()
        }
        if let query {
            matches = graph.matchingNodes(named: query).map { node in
                let direct = names(graph.directDependents(of: node.id))
                let transitive = names(graph.transitiveDependents(of: node.id))
                return DepsMatchRecord(
                    provider: node.providerID, environment: node.environmentId, environmentLabel: node.environmentLabel,
                    name: node.name, version: node.version, instanceId: node.id, installedOnRequest: node.installedOnRequest,
                    directDependencies: names(graph.directDependencies(of: node.id)),
                    transitiveDependencies: names(graph.transitiveDependencies(of: node.id)),
                    unresolvedDependencies: graph.unresolvedDependencies(of: node.id),
                    directDependents: direct, directDependentCount: direct.count,
                    transitiveDependents: transitive, transitiveDependentCount: transitive.count, isSafeToRemove: transitive.isEmpty
                )
            }
            leaves = nil
        } else {
            matches = nil
            leaves = leafNodes.map { node in
                DepsLeafRecord(
                    provider: node.providerID, environment: node.environmentId, environmentLabel: node.environmentLabel,
                    name: node.name, version: node.version, instanceId: node.id, installedOnRequest: node.installedOnRequest,
                    directDependencies: names(graph.directDependencies(of: node.id))
                )
            }
        }
    }
}
