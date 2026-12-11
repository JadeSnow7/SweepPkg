import Foundation
@testable import SweepPkgCore
import Testing

struct ReclaimAnalyzerTests {
    private func file(_ path: String, in root: URL, bytes: Int = 8192) throws {
        let target = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: target)
    }

    @Test func collectsFourSourcesAndCountsNestedPathsOnce() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let tree = try await f.linked("work")
        try file("Package.swift", in: tree)
        try file(".build/debug", in: tree)
        // The sibling shares the worktree's name prefix, but is outside its directory.
        try file("work-app/Package.swift", in: f.root)
        try file("work-app/.build/debug", in: f.root)
        try file("pkg/tool", in: f.root)
        try file("dependency/lib", in: f.root)
        try file("home/.codex/sessions/chat", in: f.root)
        let orphan = Package(name: "tool", version: "1", providerID: "homebrew_formula", installPath: f.root.path + "/pkg")
        let dependency = Package(name: "lib", version: "1", providerID: "homebrew_formula", installPath: f.root.path + "/dependency")
        let requested = Package(name: "user", version: "1", providerID: "homebrew_formula", installPath: f.root.path + "/pkg")
        let missing = Package(name: "missing", version: "1", providerID: "homebrew_formula", installPath: f.root.path + "/absent")
        let scan = PackageScanResult(providerID: "homebrew_formula", displayName: "Homebrew", status: .ok,
                                     packages: [orphan, dependency, requested, missing])
        let metadata = DependencyCollectionResult(byInstanceId: [
            orphan.analysisKey: .init(directDependencies: ["lib"], installedOnRequest: false),
            dependency.analysisKey: .init(directDependencies: [], installedOnRequest: false),
            requested.analysisKey: .init(directDependencies: [], installedOnRequest: true),
            missing.analysisKey: .init(directDependencies: [], installedOnRequest: false),
        ])
        let analyzer = ReclaimAnalyzer(worktreeAnalyzer: f.analyzer, cachesAnalyzer: .init(homeDirectory: f.root.path + "/home"),
                                       packageScan: { ([scan], metadata) })
        let doc = await analyzer.analyze(roots: [f.root.path], includeAIRoots: false, staleDaysThreshold: 0, top: 0)
        #expect(doc.scannedRoots == [f.root.path] && doc.warnings.isEmpty)
        #expect(doc.bySource.map(\.source) == [.artifact, .cache, .packageOrphan, .worktree])
        #expect(doc.byCategory.map(\.category) == [.aiData, .buildArtifact, .gitWorktree, .package])
        let pkg = try #require(doc.items.first { $0.source == .packageOrphan })
        #expect(pkg.sizeBytes == DiskFootprint.bytes(at: orphan.installPath!) + DiskFootprint.bytes(at: dependency.installPath!))
        #expect(pkg.path == orphan.installPath && pkg.safety == .safe && pkg.suggestedCommand == "brew autoremove")
        let artifact = try #require(doc.items.first { $0.source == .artifact })
        #expect(artifact.path == f.root.path + "/work-app/.build" && artifact.safety == .safe)
        #expect(doc.summary.itemCount == 4 && doc.summary.safeCount == 2 && doc.summary.cautionCount == 2)
        let cacheBytes = DiskFootprint.bytes(at: f.root.path + "/home/.codex/sessions")
        #expect(doc.summary.cautionBytes == DiskFootprint.bytes(at: tree.path) + cacheBytes)
        #expect(doc.summary.safeBytes == pkg.sizeBytes + artifact.sizeBytes)
        #expect(doc.summary.totalBytes == doc.summary.safeBytes + doc.summary.cautionBytes)

        let filtered = await analyzer.analyze(roots: [f.root.path], includeAIRoots: false, staleDaysThreshold: 0, top: 1, onlySafe: true)
        #expect(filtered.summary == doc.summary && filtered.bySource == doc.bySource && filtered.byCategory == doc.byCategory)
        #expect(filtered.items.map(\.id) == [doc.items[0].id] && filtered.items[0].safety == .safe)
        let safe = await analyzer.analyze(roots: [f.root.path], includeAIRoots: false, staleDaysThreshold: 0, top: 0, onlySafe: true)
        #expect(safe.items.map(\.id) == doc.items.filter { $0.safety == .safe }.map(\.id))
        let sorted = doc.items.sorted {
            if $0.safety != $1.safety { return $0.safety == .safe }
            return (-$0.sizeBytes, $0.id) < (-$1.sizeBytes, $1.id)
        }
        #expect(doc.items.map(\.id) == sorted.map(\.id))
        let threshold = await analyzer.analyze(roots: [f.root.path], includeAIRoots: false, staleDaysThreshold: 0,
                                               minBytes: artifact.sizeBytes)
        #expect(threshold.items.map(\.id) == doc.items.filter { $0.sizeBytes >= artifact.sizeBytes }.map(\.id))
        let aboveAll = await analyzer.analyze(roots: [f.root.path], includeAIRoots: false, minBytes: doc.items.map(\.sizeBytes).max()! + 1)
        #expect(aboveAll.summary.itemCount == 0 && aboveAll.bySource.isEmpty && aboveAll.items.isEmpty)
    }

    @Test func excludesCacheInsideWorktreeOrContainingArtifact() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let tree = try await f.linked("work")
        try file(".npm/_cacache/content", in: tree)
        try file(".codex/cache/Package.swift", in: tree)
        try file(".codex/cache/.build/tool", in: tree)
        let nested = ReclaimAnalyzer(worktreeAnalyzer: f.analyzer, cachesAnalyzer: .init(homeDirectory: tree.path),
                                     packageScan: { Issue.record("Unexpected package scan"); return ([], .init(byInstanceId: [:])) })
        let nestedTree = await nested.analyze(roots: [f.repo.path], includeAIRoots: false, includePackages: false)
        #expect(nestedTree.items.map(\.source) == [.worktree])
        let nestedArtifact = await nested.analyze(roots: [tree.path + "/.codex/cache"], includeAIRoots: false, includePackages: false)
        #expect(Set(nestedArtifact.items.map(\.source)) == [.artifact, .cache])
        #expect(nestedArtifact.items.first { $0.source == .cache }?.path == tree.path + "/.npm/_cacache")
    }

    @Test func prunableWorktreeAtZeroThresholdAndSkippedPackageScan() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let gone = try await f.linked("gone")
        try FileManager.default.removeItem(at: gone)
        let analyzer = ReclaimAnalyzer(worktreeAnalyzer: f.analyzer, cachesAnalyzer: .init(homeDirectory: f.root.path),
                                       packageScan: { Issue.record("Unexpected package scan"); return ([], .init(byInstanceId: [:])) })
        let all = await analyzer.analyze(roots: [f.root.path], includeAIRoots: false, includePackages: false)
        #expect(all.items.map(\.path) == [gone.path])
        #expect(all.summary.safeCount == 1 && all.summary.totalBytes == 0)
        let larger = await analyzer.analyze(roots: [f.root.path], includeAIRoots: false, minBytes: 1, includePackages: false)
        #expect(larger.summary.itemCount == 0 && larger.items.isEmpty)
    }
}
