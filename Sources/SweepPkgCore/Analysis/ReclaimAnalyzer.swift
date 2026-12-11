import Foundation

public struct ReclaimAnalyzer: Sendable {
    public typealias PackageScan = @Sendable () async -> (results: [PackageScanResult], metadata: DependencyCollectionResult)

    private let worktreeAnalyzer: WorktreeAnalyzer
    private let artifactsAnalyzer: ArtifactsAnalyzer
    private let cachesAnalyzer: CachesAnalyzer
    private let packageScan: PackageScan

    public init(worktreeAnalyzer: WorktreeAnalyzer = .init(), artifactsAnalyzer: ArtifactsAnalyzer = .init(),
                cachesAnalyzer: CachesAnalyzer = .init(), packageScan: @escaping PackageScan = {
                    let results = await PackageScanner.shared.scanAll()
                    return (results, await DependencyCollector().collect(for: results))
                }) {
        self.worktreeAnalyzer = worktreeAnalyzer
        self.artifactsAnalyzer = artifactsAnalyzer
        self.cachesAnalyzer = cachesAnalyzer
        self.packageScan = packageScan
    }

    public func analyze(roots: [String] = [], includeAIRoots: Bool = true, staleDaysThreshold: Int = 14,
                        top: Int = 20, minBytes: Int64 = 0, includePackages: Bool = true,
                        onlySafe: Bool = false, now: Date = Date()) async -> ReclaimDocument {
        precondition(staleDaysThreshold >= 0 && top >= 0 && minBytes >= 0)
        var items = [ReclaimItem]()
        var warnings = [String]()
        if includePackages {
            let scan = await packageScan()
            let graph = DependencyGraph(results: scan.results, metadata: scan.metadata)
            let sizes = await DiskUsageAnalyzer.analyze(results: scan.results, graph: graph)
            warnings += scan.metadata.warnings
            for provider in scan.results {
                if case .failed(let message) = provider.status { warnings.append("\(provider.providerID): \(message)") }
                if let warning = provider.warning { warnings.append("\(provider.providerID): \(warning)") }
            }
            for size in sizes.packages {
                let id = size.instanceId ?? Package.analysisKey(provider: size.provider, environment: size.environment,
                                                                name: size.name, version: size.version)
                guard let bytes = size.exclusiveBytes, bytes > 0, bytes >= minBytes,
                      graph.node(id: id)?.installedOnRequest == false, graph.directDependents(of: id).isEmpty else { continue }
                items.append(.init(id: "package_orphan:" + id, title: "\(size.name) \(size.version)", source: .packageOrphan,
                                   category: .package, safety: .safe, sizeBytes: bytes, path: size.installPath, staleDays: nil,
                                   reasons: ["Installed as a dependency", "No incoming dependency in the scanned graph"],
                                   suggestedCommand: size.provider == "homebrew_formula" ? "brew autoremove" : nil))
            }
        }

        let trees = await worktreeAnalyzer.analyze(roots: roots, includeAIRoots: includeAIRoots,
            staleDaysThreshold: staleDaysThreshold, onlyReclaimable: true, now: now)
        var treePaths = [String]()
        for tree in trees.worktrees where (tree.sizeBytes > 0 || tree.isPrunable) && tree.sizeBytes >= minBytes {
            treePaths.append(tree.path)
            items.append(.init(id: "worktree:" + tree.id, title: URL(fileURLWithPath: tree.path).lastPathComponent,
                               source: .worktree, category: .gitWorktree, safety: tree.safety, sizeBytes: tree.sizeBytes,
                               path: tree.path, staleDays: tree.staleDays, reasons: tree.reasons, suggestedCommand: tree.suggestedCommand))
        }

        let artifacts = artifactsAnalyzer.analyze(roots: roots, staleDaysThreshold: staleDaysThreshold,
            minBytes: minBytes, onlyReclaimable: true, now: now)
        for artifact in artifacts.artifacts {
            guard !treePaths.contains(where: { containsPath($0, artifact.path) || containsPath(artifact.path, $0) }) else { continue }
            items.append(.init(id: "artifact:" + artifact.id, title: artifact.displayName + " · " + artifact.projectName,
                               source: .artifact, category: artifact.category, safety: artifact.safety, sizeBytes: artifact.sizeBytes,
                               path: artifact.path, staleDays: artifact.staleDays, reasons: artifact.reasons,
                               suggestedCommand: artifact.suggestedCommand))
        }

        let caches = cachesAnalyzer.analyze(categoryFilter: .all, includeMissing: false, now: now)
        var occupied = items.compactMap(\.path).map(entryPath)
        for cache in caches.entries where cache.sizeBytes >= minBytes {
            guard !occupied.contains(where: { containsPath($0, cache.path) || containsPath(cache.path, $0) }) else { continue }
            occupied.append(cache.path)
            items.append(.init(id: "cache:" + cache.id, title: cache.name, source: .cache, category: cache.category,
                               safety: cache.safety, sizeBytes: cache.sizeBytes, path: cache.path, staleDays: nil,
                               reasons: cache.reasons, suggestedCommand: cache.suggestedCommand))
        }
        return .init(now: now, roots: Set(trees.scannedRoots + artifacts.scannedRoots).sorted(),
                     staleDaysThreshold: staleDaysThreshold, minBytes: minBytes, items: items, onlySafe: onlySafe, top: top,
                     warnings: warnings + trees.warnings + artifacts.warnings + caches.warnings)
    }
}
