public enum GraphDiffState: String, Encodable, Sendable {
    case added, removed, updated, unchanged
}

public struct GraphNode: Encodable, Sendable {
    public let id: String
    public let provider: String
    public let environmentId: String?
    public let environmentLabel: String?
    public let clusterId: String
    public let name: String
    public let version: String
    public let instanceId: String
    public let installPath: String?
    public let installedOnRequest: Bool?
    public let inDegree: Int
    public let outDegree: Int
    public let isLeaf: Bool
    public let isOrphan: Bool
    public let isDuplicate: Bool
    public let ownBytes: Int64?
    public let exclusiveBytes: Int64?
    public let sharedBytes: Int64?
    public let closureBytes: Int64?
    public let diffState: GraphDiffState?
    public let previousVersion: String?

    init(_ node: DependencyNode, inDegree: Int, outDegree: Int, duplicate: Bool = false,
         size: PackageSizeRecord? = nil, state: GraphDiffState? = nil, previous: String? = nil) {
        id = node.id
        provider = node.providerID
        environmentId = node.environmentId
        environmentLabel = node.environmentLabel
        clusterId = GraphCluster.id(provider, environmentId)
        name = node.name
        version = node.version
        instanceId = id
        installPath = node.installPath
        installedOnRequest = node.installedOnRequest
        self.inDegree = inDegree
        self.outDegree = outDegree
        isLeaf = inDegree == 0
        isOrphan = isLeaf && installedOnRequest == false
        isDuplicate = duplicate
        ownBytes = size?.ownBytes
        sharedBytes = size?.sharedBytes
        exclusiveBytes = size?.exclusiveBytes
        closureBytes = size?.closureBytes
        diffState = state
        previousVersion = previous
    }
}

public struct GraphEdge: Encodable, Hashable, Sendable {
    public enum Kind: String, Encodable, Sendable {
        case dependsOn = "depends_on"
        case duplicateOf = "duplicate_of"
    }

    public let id: String
    public let source: String
    public let target: String
    public let kind: Kind
    public let diffState: GraphDiffState?

    init(_ source: String, _ target: String, kind: Kind = .dependsOn, state: GraphDiffState? = nil) {
        self.source = source
        self.target = target
        self.kind = kind
        diffState = state
        id = "\(kind.rawValue):\(source)\(kind == .duplicateOf ? "<->" : "->")\(target)"
    }
}

public struct GraphCluster: Encodable, Sendable {
    public let id: String
    public let provider: String
    public let displayName: String
    public let environmentId: String?
    public let environmentLabel: String?
    public let nodeCount: Int
    public let totalBytes: Int64?
    public let runtimeProviderNodeId: String?

    static func id(_ provider: String, _ environment: String?) -> String {
        environment.map { "env:\(provider):\($0)" } ?? "provider:\(provider)"
    }
}

public struct GraphClusterLink: Encodable, Sendable {
    public let id: String
    public let kind = "runtime_provides"
    public let sourceNodeId: String
    public let targetClusterId: String

    init(source: String, cluster: String) {
        sourceNodeId = source
        targetClusterId = cluster
        id = "runtime_provides:\(source)->\(cluster)"
    }
}

public struct GraphSummary: Encodable, Sendable {
    public let nodeCount: Int
    public let edgeCount: Int
    public let clusterCount: Int
    public let clusterLinkCount: Int
    public let orphanCount: Int
    public let duplicateGroupCount: Int
    public let totalBytes: Int64?
    public let addedCount: Int?
    public let removedCount: Int?
    public let updatedCount: Int?
}

public struct GraphDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "graph"
    public let generatedAt: String
    public let tool = ToolInfo()
    public let mode: String
    public let summary: GraphSummary
    public let warnings: [String]
    public let clusters: [GraphCluster]
    public let clusterLinks: [GraphClusterLink]
    public let nodes: [GraphNode]
    public let edges: [GraphEdge]

    public init(results: [PackageScanResult], graph: DependencyGraph, sizes: DiskUsageReport? = nil,
                warnings: [String] = [], generatedAt: String = SweepPkgJSON.timestamp()) {
        var edges = Set<GraphEdge>()
        var duplicates = Set<String>()
        let groups = DuplicateAnalyzer.analyze(results)
        for group in groups {
            let ids = Set(group.instances.map {
                $0.instanceId ?? Package.analysisKey(provider: $0.provider, environment: $0.environment, name: $0.name, version: $0.version)
            }.filter { graph.node(id: $0) != nil }).sorted()
            guard let anchor = ids.first else { continue }
            duplicates.formUnion(ids)
            for other in ids.dropFirst() { edges.insert(GraphEdge(anchor, other, kind: .duplicateOf)) }
        }
        var measurements = [String: PackageSizeRecord]()
        for size in sizes?.packages ?? [] {
            let id = size.instanceId ?? Package.analysisKey(provider: size.provider, environment: size.environment, name: size.name, version: size.version)
            measurements[id] = size
        }
        let nodes = graph.nodes.map { node in
            let targets = graph.directDependencies(of: node.id)
            for target in targets { edges.insert(GraphEdge(node.id, target.id)) }
            return GraphNode(node, inDegree: graph.directDependents(of: node.id).count, outDegree: targets.count,
                             duplicate: duplicates.contains(node.id), size: measurements[node.id])
        }
        let names = Dictionary(results.map { ($0.providerID, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        let links = RuntimeClusterLinks.resolve(results: results, nodes: graph.nodes)
        self.init(mode: "live", nodes: nodes, edges: edges, names: names, runtimes: links, sizes: sizes,
                  duplicateCount: groups.count, warnings: warnings + (sizes?.warnings ?? []), generatedAt: generatedAt)
    }

    init(mode: String, nodes: [GraphNode], edges: Set<GraphEdge>, names: [String: String],
         runtimes: [String: String] = [:], sizes: DiskUsageReport? = nil, duplicateCount: Int = 0,
         warnings: [String], generatedAt: String) {
        self.mode = mode
        self.generatedAt = generatedAt
        self.nodes = nodes.sorted { $0.id < $1.id }
        self.edges = edges.sorted { $0.id < $1.id }
        self.warnings = Set(warnings).sorted()
        clusters = Dictionary(grouping: self.nodes, by: \.clusterId).map { id, members in
            let node = members[0]
            let providerName = names[node.provider] ?? node.provider
            let label = node.environmentLabel ?? node.environmentId
            return GraphCluster(id: id, provider: node.provider, displayName: providerName + (label.map { " · " + $0 } ?? ""),
                                environmentId: node.environmentId, environmentLabel: node.environmentLabel, nodeCount: members.count,
                                totalBytes: sizes?.clusterBytes[id], runtimeProviderNodeId: runtimes[id])
        }.sorted { $0.id < $1.id }
        clusterLinks = clusters.compactMap { cluster in
            cluster.runtimeProviderNodeId.map { GraphClusterLink(source: $0, cluster: cluster.id) }
        }.sorted { $0.id < $1.id }
        summary = GraphSummary(nodeCount: nodes.count, edgeCount: edges.count, clusterCount: clusters.count,
                               clusterLinkCount: clusterLinks.count, orphanCount: nodes.count { $0.isOrphan },
                               duplicateGroupCount: duplicateCount, totalBytes: sizes?.summary.totalBytes,
                               addedCount: mode == "diff" ? nodes.count { $0.diffState == .added } : nil,
                               removedCount: mode == "diff" ? nodes.count { $0.diffState == .removed } : nil,
                               updatedCount: mode == "diff" ? nodes.count { $0.diffState == .updated } : nil)
    }
}
