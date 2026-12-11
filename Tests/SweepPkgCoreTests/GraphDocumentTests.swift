import Foundation
@testable import SweepPkgCore
import Testing

struct GraphDocumentTests {
    private func scan(_ provider: String, _ packages: [Package], envs: [EnvironmentScanResult] = []) -> PackageScanResult {
        PackageScanResult(providerID: provider, displayName: provider, status: .ok, packages: packages, environments: envs)
    }

    @Test func duplicateStarsDegreesClustersAndOrdering() throws {
        let packages = ["c", "a", "b"].map { Package(name: "lib", version: "1", providerID: "pip", environmentId: $0, instanceId: $0) }
        let app = Package(name: "app", version: "1", providerID: "pip", environmentId: "a", instanceId: "app")
        let results = [scan("pip", packages + [app]), scan("npm", [Package(name: "lib", version: "2", providerID: "npm")])]
        let metadata = DependencyCollectionResult(byInstanceId: ["app": .init(directDependencies: ["LIB", "missing"], installedOnRequest: false)])
        let graph = DependencyGraph(results: results, metadata: metadata)
        let doc = GraphDocument(results: results, graph: graph)
        #expect(doc.mode == "live" && doc.summary.nodeCount == 5 && doc.summary.clusterCount == 4)
        #expect(doc.summary.orphanCount == 1 && doc.summary.duplicateGroupCount == 2)
        let ids = doc.nodes.map(\.id)
        #expect(ids == ids.sorted())
        #expect(doc.edges.map(\.id) == doc.edges.map(\.id).sorted())
        #expect(doc.edges.allSatisfy { ids.contains($0.source) && ids.contains($0.target) })
        let duplicateEdges = doc.edges.filter { $0.kind == .duplicateOf }
        #expect(duplicateEdges.count == 3)
        #expect(duplicateEdges.allSatisfy { $0.source == "a" && $0.source < $0.target })
        #expect(doc.nodes.filter(\.isDuplicate).count == 4)
        #expect(doc.edges.filter { $0.kind == .dependsOn }.map(\.id) == ["depends_on:app->a"])
        let orphan = try #require(doc.nodes.first { $0.id == "app" })
        #expect(orphan.isOrphan && orphan.isLeaf && orphan.inDegree == 0 && orphan.outDegree == 1)
        #expect(doc.nodes.first { $0.id == "a" }?.inDegree == 1)
        #expect(doc.clusters.map(\.id) == ["env:pip:a", "env:pip:b", "env:pip:c", "provider:npm"])
        #expect(doc.summary.totalBytes == nil && doc.nodes.allSatisfy { $0.ownBytes == nil })
    }

    @Test func runtimeLinksRequireCanonicalPathEvidence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        func path(_ name: String) -> String { root.appendingPathComponent(name).path }
        for dir in ["python/bin", "python-other/bin", "node/bin", "v1/bin", "v2", "v3", "n/bin", "n-direct"] {
            try fm.createDirectory(atPath: path(dir), withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: root) }
        for file in ["python/bin/python3", "node/bin/node", "node/bin/npm"] { try Data().write(to: root.appendingPathComponent(file)) }
        for (link, target) in [("v1/bin/python3", "python/bin/python3"), ("n/bin/node", "node/bin/node"), ("n-direct/npm", "node/bin/npm")] {
            try fm.createSymbolicLink(atPath: path(link), withDestinationPath: path(target))
        }
        for (env, home) in [("v2", "python/bin"), ("v3", "python-other/bin")] {
            try "home = \(path(home))\n".write(toFile: path(env + "/pyvenv.cfg"), atomically: false, encoding: .utf8)
        }
        func ecosystem(_ provider: String, _ environments: [(String, String)]) -> PackageScanResult {
            let records = environments.map { id, exec in
                EnvironmentScanResult(id: id, label: id, kind: .custom, executablePath: path(exec), rootPath: path(id), status: .ok)
            }
            let packages = records.map { Package(name: "package", version: "1", providerID: provider, environmentId: $0.id, instanceId: $0.id) }
            return scan(provider, packages, envs: records)
        }
        let formulas = [("python@3.13", "python"), ("node", "node")].map {
            Package(name: $0.0, version: "1", providerID: "homebrew_formula", installPath: path($0.1), instanceId: $0.1)
        }
        let results = [scan("homebrew_formula", formulas), ecosystem("npm", [("n", "n/bin/npm"), ("n-direct", "n-direct/npm")]),
                       ecosystem("pip", [("v1", "v1/bin/python3"), ("v2", "v2/python"), ("v3", "v3/python"), ("missing", "python/bin/missing")])]
        let doc = GraphDocument(results: results, graph: DependencyGraph(results: results, metadata: .init(byInstanceId: [:])))
        #expect(doc.summary.clusterLinkCount == 4)
        let links = Dictionary(uniqueKeysWithValues: doc.clusterLinks.map { ($0.targetClusterId, $0.sourceNodeId) })
        #expect(links == ["env:pip:v1": "python", "env:pip:v2": "python", "env:npm:n": "node", "env:npm:n-direct": "node"])
        #expect(doc.clusters.allSatisfy { $0.runtimeProviderNodeId == links[$0.id] })
    }

    @Test func clusterSizeDeduplicatesSharedFiles() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(repeating: 42, count: 8192).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let packages = ["one", "two"].map { Package(name: $0, version: "1", providerID: "gem", installPath: file.path) }
        let results = [scan("gem", packages)]
        let graph = DependencyGraph(results: results, metadata: .init(byInstanceId: [:]))
        let report = await DiskUsageAnalyzer.analyze(results: results, graph: graph)
        let doc = GraphDocument(results: results, graph: graph, sizes: report)
        let own = try #require(doc.nodes.first?.ownBytes)
        #expect(own > 0 && doc.summary.totalBytes == own && doc.clusters.first?.totalBytes == own)
        #expect(doc.nodes.allSatisfy { $0.exclusiveBytes == own && $0.sharedBytes == 0 && $0.closureBytes == own })
    }

    private func snapshot(version: Int, rows: [(String, String, [String]?)], complete: Bool = true) throws -> SnapshotDocument {
        let packages = rows.map { name, v, dependencies in
            var pkg: [String: Any] = ["name": name, "version": v]
            pkg["dependencies"] = dependencies
            if version == 2 {
                pkg["environmentId"] = "env"
                pkg["instanceId"] = "\(name)@\(v)"
            }
            return pkg
        }
        var provider: [String: Any] = ["id": "npm", "displayName": "npm", "packages": packages, "status": "ok",
                                       "complete": complete, "scanDurationMs": 0, "executablePath": "/bin/npm"]
        if version == 2 {
            provider["environments"] = [["id": "env", "label": "npm", "kind": "custom", "executablePath": "/bin/npm",
                                         "status": "ok", "complete": complete, "scanDurationMs": 0]]
        }
        let json: [String: Any] = ["kind": "snapshot", "schemaVersion": version, "generatedAt": "now", "scope": ["npm"],
                                   "tool": ["name": "sweep-pkg", "version": "test"], "providers": [provider],
                                   "host": ["os": "Linux", "arch": "arm64", "osVersion": "0"]]
        return try JSONDecoder().decode(SnapshotDocument.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test(arguments: [1, 2]) func diffAcrossVersions(beforeVersion: Int) throws {
        let before = try snapshot(version: beforeVersion, rows: [("app", "1", ["lib", "out"]), ("lib", "1", []), ("out", "1", [])])
        let after = try snapshot(version: 2, rows: [("app", "2", ["lib", "in"]), ("lib", "1", []), ("in", "1", [])])
        let doc = GraphDocument(before: before, after: after, beforeFile: "before", afterFile: "after")
        #expect(doc.mode == "diff" && doc.nodes.count == 4 && doc.warnings.isEmpty)
        #expect(doc.summary.addedCount == 1 && doc.summary.removedCount == 1 && doc.summary.updatedCount == 1)
        let states = Dictionary(uniqueKeysWithValues: doc.nodes.map { ($0.name, $0.diffState) })
        #expect(states == ["app": .updated, "lib": .unchanged, "in": .added, "out": .removed])
        #expect(doc.nodes.first { $0.name == "app" }?.previousVersion == "1")
        let endpoints = Dictionary(uniqueKeysWithValues: doc.nodes.map { ($0.id, $0.name) })
        #expect(doc.edges.count == 3 && doc.edges.allSatisfy { endpoints[$0.source] == "app" && $0.kind == .dependsOn })
        let edgeStates = Dictionary(uniqueKeysWithValues: doc.edges.map { (endpoints[$0.target], $0.diffState) })
        #expect(edgeStates == ["in": .added, "out": .removed, "lib": .unchanged])
    }

    @Test func simultaneousVersionsPreserveSurvivors() throws {
        let before = try snapshot(version: 2, rows: [("lib", "1", []), ("lib", "2", []), ("client", "1", ["lib"])])
        let after = try snapshot(version: 2, rows: [("lib", "2", []), ("lib", "3", []), ("client", "1", ["lib"])])
        let doc = GraphDocument(before: before, after: after, beforeFile: "a", afterFile: "b")
        #expect(doc.nodes.count == 3 && doc.summary.updatedCount == 1)
        #expect(doc.nodes.first { $0.id == "lib@2" }?.diffState == .unchanged)
        #expect(doc.nodes.first { $0.id == "lib@3" }?.previousVersion == "1")
        #expect(doc.edges.count == 2 && doc.edges.allSatisfy { $0.diffState == .unchanged })
    }

    @Test func incomparableAndUncollectedDependencies() throws {
        let legacy = try snapshot(version: 1, rows: [("pkg", "1", nil), ("lib", "1", nil)])
        let modern = try snapshot(version: 2, rows: [("pkg", "1", ["lib"]), ("lib", "1", [])])
        let doc = GraphDocument(before: legacy, after: modern, beforeFile: "a", afterFile: "b")
        #expect(doc.edges.count == 1 && doc.edges[0].diffState == .added && !doc.warnings.isEmpty)
        let partial = try snapshot(version: 2, rows: [], complete: false)
        let failed = GraphDocument(before: modern, after: partial, beforeFile: "a", afterFile: "b")
        #expect(failed.summary.removedCount == 0 && failed.nodes.count == 2 && !failed.warnings.isEmpty)
        #expect(failed.nodes.allSatisfy { $0.diffState == nil })
    }
}
