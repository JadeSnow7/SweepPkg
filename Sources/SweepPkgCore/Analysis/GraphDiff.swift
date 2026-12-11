private struct GraphPackageKey: Hashable {
    let provider: String
    let environment: String?
    let name: String

    init(_ provider: String, _ environment: String?, _ name: String) {
        self.provider = provider
        self.environment = environment
        self.name = name
    }

    init(_ node: DependencyNode) {
        self.init(node.providerID, node.environmentId, node.name)
    }
}

private struct SnapshotGraph {
    let graph: DependencyGraph
    let recordedDependencies: Set<String>

    init(_ snapshot: SnapshotDocument, counterpart: SnapshotDocument) {
        var metadata = [String: PackageDependencyInfo]()
        let results = snapshot.providers.map { provider in
            // SnapshotDiffer compares a v1 provider only to a unique v2 executable match.
            var environments = provider.environments ?? []
            var legacyEnvironment: EnvironmentScanRecord?
            if snapshot.schemaVersion == 1, counterpart.schemaVersion > 1 {
                environments = counterpart.providers.first { $0.id == provider.id }?.environments ?? []
                let matches = environments.filter { $0.executablePath == provider.executablePath }
                if matches.count == 1 { legacyEnvironment = matches[0] }
            }
            let labels = Dictionary(environments.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
            let packages = provider.packages.map { record in
                let environment = legacyEnvironment?.id ?? record.environmentId
                let package = Package(name: record.name, version: record.version, providerID: provider.id,
                                      installPath: record.installPath, environmentId: environment,
                                      environmentLabel: environment.flatMap { labels[$0] }, instanceId: record.instanceId)
                if let deps = record.dependencies {
                    metadata[package.analysisKey] = PackageDependencyInfo(directDependencies: deps)
                }
                return package
            }
            return PackageScanResult(providerID: provider.id, displayName: provider.displayName, status: .ok, packages: packages)
        }
        graph = DependencyGraph(results: results, metadata: DependencyCollectionResult(byInstanceId: metadata))
        recordedDependencies = Set(metadata.keys)
    }

    func edges(remapping ids: [String: String] = [:]) -> Set<GraphEdge> {
        var edges = Set<GraphEdge>()
        for node in graph.nodes {
            for target in graph.directDependencies(of: node.id) {
                edges.insert(GraphEdge(ids[node.id] ?? node.id, ids[target.id] ?? target.id))
            }
        }
        return edges
    }
}

extension GraphDocument {
    public init(before: SnapshotDocument, after: SnapshotDocument, beforeFile: String, afterFile: String,
                generatedAt: String = SweepPkgJSON.timestamp()) {
        let diff = SnapshotDiffer.compare(before: before, after: after, beforeFile: beforeFile, afterFile: afterFile, generatedAt: generatedAt)
        let old = SnapshotGraph(before, counterpart: after)
        let new = SnapshotGraph(after, counterpart: before)
        let oldGroups = Dictionary(grouping: old.graph.nodes, by: GraphPackageKey.init)
        let newGroups = Dictionary(grouping: new.graph.nodes, by: GraphPackageKey.init)
        let changes = Set(diff.changes.map { GraphPackageKey($0.provider, $0.environment, $0.name) })
        var oldIDs = [String: String]()
        var states = [String: GraphDiffState]()
        var previousVersions = [String: String]()
        var members = [String: DependencyNode]()

        let incomparable = Dictionary(grouping: diff.incomparable, by: \.provider)
        var unknownIDs = Set<String>()
        for key in Set(oldGroups.keys).union(newGroups.keys) {
            let oldNodes = oldGroups[key] ?? []
            let later = newGroups[key] ?? []
            let comparable = !(incomparable[key.provider] ?? []).contains {
                $0.environment == nil || $0.environment == key.environment
            }
            let changed = changes.contains(key)
            let survivingIDs = Set(later.filter { old.graph.node(id: $0.id)?.version == $0.version }.map(\.id))
            var earlier = oldNodes.filter { !survivingIDs.contains($0.id) }
            var unmatched = [DependencyNode]()
            // Reserve exact instance/version matches before pairing the remaining versions.
            for node in later {
                members[node.id] = node
                if !comparable { unknownIDs.insert(node.id) }
                if survivingIDs.contains(node.id) {
                    if comparable { states[node.id] = .unchanged }
                } else if let index = earlier.firstIndex(where: { $0.version == node.version }) {
                    oldIDs[earlier.remove(at: index).id] = node.id
                    if comparable { states[node.id] = .unchanged }
                } else {
                    unmatched.append(node)
                }
            }
            for node in unmatched {
                if changed && !earlier.isEmpty {
                    let previous = earlier.removeFirst()
                    oldIDs[previous.id] = node.id
                    previousVersions[node.id] = previous.version
                    states[node.id] = .updated
                } else if comparable {
                    states[node.id] = .added
                }
            }
            for node in earlier {
                members[node.id] = node
                if comparable { states[node.id] = .removed } else { unknownIDs.insert(node.id) }
            }
        }
        let beforeEdges = old.edges(remapping: oldIDs)
        let afterEdges = new.edges()
        let oldSources = Set(old.recordedDependencies.map { oldIDs[$0] ?? $0 })
        var edges = Set<GraphEdge>()
        var incoming = [String: Int]()
        var outgoing = [String: Int]()
        var missingDependencyMetadata = false
        for edge in beforeEdges.union(afterEdges) {
            let state: GraphDiffState?
            if unknownIDs.contains(edge.source) || unknownIDs.contains(edge.target) {
                state = nil
            } else if !beforeEdges.contains(edge) {
                state = .added
                if states[edge.source] != .added && !oldSources.contains(edge.source) { missingDependencyMetadata = true }
            } else if !afterEdges.contains(edge) {
                state = .removed
                if states[edge.source] != .removed && !new.recordedDependencies.contains(edge.source) { missingDependencyMetadata = true }
            } else {
                state = .unchanged
            }
            edges.insert(GraphEdge(edge.source, edge.target, state: state))
            incoming[edge.target, default: 0] += 1
            outgoing[edge.source, default: 0] += 1
        }
        let nodes = members.values.map { node in
            GraphNode(node, inDegree: incoming[node.id] ?? 0, outDegree: outgoing[node.id] ?? 0,
                      state: states[node.id], previous: previousVersions[node.id])
        }
        let names = Dictionary((before.providers + after.providers).map { ($0.id, $0.displayName) }, uniquingKeysWith: { _, last in last })
        var warnings = diff.incomparable.map {
            "Cannot compare \($0.provider)\($0.environment.map { " · " + $0 } ?? ""): \($0.reason.rawValue)"
        }
        if missingDependencyMetadata {
            warnings.append("Dependency metadata was not recorded on both sides for some edges.")
        }
        self.init(mode: "diff", nodes: nodes, edges: edges, names: names, warnings: warnings, generatedAt: generatedAt)
    }
}
