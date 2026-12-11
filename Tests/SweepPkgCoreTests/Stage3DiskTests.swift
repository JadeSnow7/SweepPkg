import Foundation
@testable import SweepPkgCore
import Testing
#if os(Linux)
import Glibc
#else
import Darwin
#endif

private struct DiskFixture {
    let root: URL

    init() throws {
        root = URL(fileURLWithPath: try #require(canonicalPath(FileManager.default.temporaryDirectory.path)))
            .appendingPathComponent("sweep test's " + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    func path(_ name: String) -> String { root.appendingPathComponent(name).path }

    func directory(_ name: String) throws {
        try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: true)
    }

    func write(_ name: String, bytes: Int = 8192) throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
    }

    func link(_ name: String, to target: String, symbolic: Bool = true) throws {
        if symbolic {
            try FileManager.default.createSymbolicLink(atPath: path(name), withDestinationPath: path(target))
        } else {
            try FileManager.default.linkItem(atPath: path(target), toPath: path(name))
        }
    }

    func allocated(_ name: String) throws -> Int64 {
        let info = try #require(fileInfo(path(name)))
        return Int64(info.st_blocks) * 512
    }
}

struct Stage3DiskTests {
    @Test func artifactCatalogRequiresProjectEvidenceAndStopsAtMatches() throws {
        let f = try DiskFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let examples = [
            ("swift_build", ".build", "Package.swift"), ("rust_target", "target", "Cargo.toml"),
            ("maven_target", "target", "pom.xml"), ("node_modules", "node_modules", "package.json"),
            ("js_dist", "dist", "package.json"), ("nextjs_build", ".next", "package.json"),
            ("nuxt_build", ".nuxt", "package.json"), ("vite_cache", ".vite", "vite.config.ts"),
            ("project_out", "out", "Makefile"), ("xcode_derived_data", "DerivedData", "Demo.xcworkspace"),
            ("project_build", "build", "Demo.xcodeproj"), ("python_cache", "__pycache__", "main.py"),
            ("pytest_cache", ".pytest_cache", "conftest.py"), ("python_venv", ".venv", ".venv/pyvenv.cfg")
        ]
        for (kind, directory, marker) in examples {
            let markerPath = kind + "/" + marker
            if marker.hasSuffix(".xcodeproj") || marker.hasSuffix(".xcworkspace") { try f.directory(markerPath) }
            else { try f.write(markerPath) }
            try f.write(kind + "/" + directory + "/nested/Cargo.toml")
            try f.write(kind + "/" + directory + "/nested/target/file")
            try f.directory("unmarked/" + directory)
        }
        try f.write(".git/Package.swift")
        try f.write(".git/.build/ignored")
        try f.link("alias", to: "node_modules")
        try f.write("symlink/package.json")
        try f.link("symlink/node_modules", to: "node_modules/node_modules")
        try f.directory("fake/target")
        try f.link("fake/Cargo.toml", to: "rust_target/Cargo.toml")
        let analyzer = ArtifactsAnalyzer()
        let doc = analyzer.analyze(roots: [f.root.path, f.path("rust_target/target/nested"), f.root.path],
                                   maxDepth: 8, staleDaysThreshold: 0, onlyReclaimable: true)
        #expect(doc.warnings.isEmpty)
        #expect(doc.summary.projectCount == examples.count)
        #expect(doc.summary.artifactCount == examples.count)
        #expect(Set(doc.artifacts.map(\.kind)) == Set(examples.map { $0.0 }))
        #expect(doc.summary.safeCount == examples.count - 2)
        #expect(doc.artifacts.allSatisfy { $0.category == .buildArtifact && !$0.reasons.isEmpty })
        let swift = try #require(doc.artifacts.first { $0.kind == "swift_build" })
        #expect(swift.fileCount == 2)
        #expect(swift.suggestedCommand == "swift package --package-path " + shellQuote(f.path("swift_build")) + " clean")
        #expect(doc.artifacts.last?.safety == .caution)
        let early = analyzer.analyze(roots: [f.root.path], maxDepth: 1)
        #expect(early.artifacts.isEmpty)
        let filtered = analyzer.analyze(roots: [f.root.path], minBytes: .max)
        #expect(filtered.summary.artifactCount == 0)
        #expect(filtered.byKind.isEmpty)
    }

    @Test func lockfilesAndNewestDescendantControlSafetyInBothCommands() throws {
        let f = try DiskFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("package.json")
        try f.write("node_modules/pkg/live.js")
        try f.write("venv/pyvenv.cfg")
        let future = Date().addingTimeInterval(16 * 86_400)
        for lock in ArtifactCatalog.lockfiles {
            try f.write(lock)
            let records = ArtifactsAnalyzer().analyze(roots: [f.root.path], now: future).artifacts
            let node = try #require(records.first { $0.kind == "node_modules" })
            #expect(node.safety == .safe)
            #expect(node.reasons.contains { $0.contains(lock) })
            #expect(records.first { $0.kind == "python_venv" }?.safety == .caution)
            let disk = try DiskTreeAnalyzer().analyze(targetPath: f.path("node_modules"), now: future)
            #expect(disk.root.safety == node.safety)
            #expect(disk.root.reclaimableBytes == node.sizeBytes)
            try FileManager.default.removeItem(atPath: f.path(lock))
        }
        let noLock = ArtifactsAnalyzer().analyze(roots: [f.root.path], now: future)
        #expect(noLock.artifacts.allSatisfy { $0.safety == .caution })
        try f.write("bun.lock")
        try FileManager.default.setAttributes([.modificationDate: future], ofItemAtPath: f.path("node_modules/pkg/live.js"))
        let active = ArtifactsAnalyzer().analyze(roots: [f.path("node_modules")], now: future)
        #expect(active.artifacts.first?.staleDays == 0)
        #expect(active.artifacts.first?.safety == .caution)
        let tree = try DiskTreeAnalyzer().analyze(targetPath: f.path("node_modules"), maxDepth: 0, now: future)
        #expect(tree.root.lastModifiedAt == active.artifacts.first?.lastModifiedAt)
        #expect(tree.root.cautionBytes == tree.root.physicalBytes)
    }

    @Test(arguments: [CachePlatform.macos, .linux])
    func cacheCatalogPlatformAndFilters(platform: CachePlatform) throws {
        let f = try DiskFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let mac = platform == .macos
        let analyzer = CachesAnalyzer(homeDirectory: f.root.path, platform: platform)
        let all = analyzer.analyze(includeMissing: true)
        #expect(all.entries.count == (mac ? 30 : 26))
        #expect(all.entries.allSatisfy { !$0.exists && $0.lastModifiedAt == nil && $0.sizeBytes == 0 })
        #expect(all.entries.contains { $0.path == f.path(mac ? "Library/pnpm/store" : ".local/share/pnpm/store") })
        #expect(all.entries.contains { $0.path == f.path(mac ? "Library/Caches/Homebrew" : ".cache/homebrew") })
        #expect(all.entries.contains { $0.path == f.path(mac ? "Library/Caches/ms-playwright" : ".cache/ms-playwright") })
        #expect(all.entries.contains { $0.name == "Xcode DerivedData" } == mac)
        for entry in all.entries {
            try f.write(String(entry.path.dropFirst(f.root.path.count + 1)) + "/payload")
        }
        for filter in CacheFilter.allCases {
            let matches = analyzer.analyze(categoryFilter: filter)
            #expect(matches.warnings.isEmpty)
            let expected = all.entries.filter { filter == .all || $0.category.rawValue == filter.rawValue }
            #expect(Set(matches.entries.map(\.path)) == Set(expected.map(\.path)))
            #expect(matches.entries.allSatisfy { $0.fileCount == 1 && $0.safety == ($0.category == .aiData ? .caution : .safe) })
        }
    }

    @Test func cacheHardlinksAndRedirectedPaths() throws {
        let f = try DiskFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write(".codex/sessions/history", bytes: 65536)
        try f.directory(".codex/cache")
        try f.link(".codex/cache/copy", to: ".codex/sessions/history", symbolic: false)
        try f.write("elsewhere/uv/payload")
        try f.link(".cache", to: "elsewhere")
        try f.link(".codex/packages", to: "elsewhere")
        let doc = CachesAnalyzer(homeDirectory: f.root.path, platform: .linux).analyze()
        #expect(doc.entries.count == 2)
        #expect(doc.entries.allSatisfy { $0.fileCount == 1 })
        let safe = try f.allocated(".codex/cache")
        let caution = try f.allocated(".codex/sessions") + f.allocated(".codex/sessions/history")
        #expect(doc.summary.safeBytes == safe)
        #expect(doc.summary.cautionBytes == caution)
        #expect(doc.summary.totalBytes == safe + caution)
        #expect(doc.byCategory.reduce(0) { $0 + $1.totalBytes } == safe + caution)
        #expect(!doc.warnings.isEmpty)
    }

    @Test func diskClassifiesAllCategoriesAndAttributesLeafBytes() throws {
        let f = try DiskFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let entries: [(String, DiskCategory, SafetyGrade)] = [
            (".cache/pip", .packageCache, .safe), (".codex/cache", .aiCache, .safe),
            (".codex/sessions", .aiData, .caution), (".git", .gitObject, .protected),
            ("linked", .gitWorktree, .caution), ("target", .buildArtifact, .safe),
            ("Cellar", .package, .protected), ("node_modules", .package, .protected), ("App.app", .general, .protected)
        ]
        for (path, _, _) in entries { try f.write(path + "/leaf.swift") }
        try f.write("Cargo.toml")
        try f.write("linked/.git")
        let tree = try DiskTreeAnalyzer(homeDirectory: f.root.path, platform: .linux)
            .analyze(targetPath: f.root.path, maxDepth: 4, topChildren: 30, minPercent: 0, staleDaysThreshold: 0)
        func flatten(_ node: DiskTreeNode) -> [DiskTreeNode] { [node] + (node.children ?? []).flatMap(flatten) }
        let nodes = Dictionary(uniqueKeysWithValues: flatten(tree.root).map { ($0.path, $0) })
        #expect(tree.warnings.isEmpty)
        #expect(Set(tree.byCategory.map(\.category)) == Set(DiskCategory.allCases))
        for (path, category, safety) in entries {
            let node = try #require(nodes[f.path(path)])
            #expect(node.category == category)
            #expect(node.safety == safety)
            #expect(nodes[f.path(path + "/leaf.swift")]?.category == category)
            #expect(node.reclaimableBytes == (safety == .safe ? node.physicalBytes : 0))
            #expect(node.cautionBytes == (safety == .caution ? node.physicalBytes : 0))
        }
        for category in DiskCategory.allCases where category != .general {
            let group = try #require(tree.byCategory.first { $0.category == category })
            let classified = entries.filter { $0.1 == category }
            let expected = try classified.map { entry in try #require(nodes[f.path(entry.0)]).physicalBytes }.reduce(0, +)
            #expect(group.physicalBytes == expected)
        }
        #expect(nodes[f.path("App.app")]?.fileKind == .app)
        #expect(nodes[f.path("App.app/leaf.swift")]?.fileKind == .code)
        #expect(tree.byCategory.reduce(0) { $0 + $1.physicalBytes } == tree.summary.totalPhysicalBytes)
        #expect(tree.byCategory.reduce(0) { $0 + $1.reclaimableBytes } == tree.summary.reclaimableBytes)
        #expect(tree.byCategory.reduce(0) { $0 + $1.cautionBytes } == tree.summary.cautionBytes)
        for (name, kind) in [("x.PNG", DiskFileKind.media), ("x.zip", .archive), ("x.dmg", .diskImage),
                             ("x.pdf", .document), ("x", .other)] {
            #expect(DiskFileKind.classify(name: name) == kind)
        }
    }

    @Test func shallowOutputStillMeasuresDeepDirectoryChains() throws {
        let f = try DiskFixture()
        var directories = [f.root.path]
        defer { for path in directories.reversed() { _ = rmdir(path) } }
        #if os(Linux)
        let depth = 1600
        #else
        let depth = 300
        #endif
        var path = f.root.path
        for _ in 0..<depth {
            path += "/d"
            try #require(mkdir(path, 0o700) == 0)
            directories.append(path)
        }
        let result = try DiskTreeAnalyzer().analyze(targetPath: f.root.path, maxDepth: 0)
        #expect(result.warnings.isEmpty)
        #expect(result.root.children == nil)
        #expect(result.summary.dirCount == depth + 1)
    }

    @Test func diskDepthFoldingLinksAndInodeTotals() throws {
        let f = try DiskFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("tree/.codex/sessions/a")
        try f.write("tree/.codex/cache/b")
        try f.write("tree/large", bytes: 131072)
        try f.link("tree/hardlink", to: "tree/large", symbolic: false)
        try f.write("outside/ignored", bytes: 262144)
        try f.link("tree/link", to: "outside")
        let analyzer = DiskTreeAnalyzer(homeDirectory: f.path("tree"))
        let full = try analyzer.analyze(targetPath: f.path("tree"), maxDepth: 6, minPercent: 0)
        let hidden = try analyzer.analyze(targetPath: f.path("tree"), maxDepth: 0)
        #expect(hidden.root.children == nil)
        let counted = ["tree", "tree/.codex", "tree/.codex/sessions", "tree/.codex/sessions/a", "tree/.codex/cache",
                       "tree/.codex/cache/b", "tree/large", "tree/link"]
        let infos = try counted.map { try #require(fileInfo(f.path($0))) }
        #expect(hidden.summary.totalPhysicalBytes == infos.reduce(Int64(0)) { $0 + Int64($1.st_blocks) * 512 })
        #expect(hidden.summary.totalLogicalBytes == infos.reduce(Int64(0)) { $0 + Int64($1.st_size) })
        #expect(hidden.summary.fileCount == 4)
        #expect(hidden.summary.dirCount == 4)
        #expect(hidden.root.lastModifiedAt == full.root.lastModifiedAt)
        let children = try #require(full.root.children)
        #expect(children.first?.name == "hardlink")
        let link = try #require(children.first { $0.name == "link" })
        #expect(link.isSymlink && link.children == nil)
        let linkRoot = try analyzer.analyze(targetPath: f.path("tree/link") + "/")
        #expect(linkRoot.root.isSymlink)
        #expect(linkRoot.root.logicalBytes == link.logicalBytes)
        let dottedLink = try analyzer.analyze(targetPath: f.path("tree/link") + "/./")
        #expect(dottedLink.root.isSymlink)

        for (limit, percent) in [(1, 0.0), (12, 100.0)] {
            let tree = try analyzer.analyze(targetPath: f.path("tree"), topChildren: limit, minPercent: percent)
            let displayed = try #require(tree.root.children)
            let other = try #require(displayed.last)
            #expect(other.isCollapsedOther == true)
            let rest = children.dropFirst(displayed.count - 1)
            #expect(other.collapsedCount == rest.count)
            for field in [\DiskTreeNode.physicalBytes, \.logicalBytes, \.cautionBytes, \.reclaimableBytes] {
                #expect(other[keyPath: field] == rest.reduce(0) { $0 + $1[keyPath: field] })
            }
            #expect(other.fileCount == rest.reduce(0) { $0 + $1.fileCount })
            #expect(other.dirCount == rest.reduce(0) { $0 + $1.dirCount })
            #expect(tree.root.physicalBytes == hidden.root.physicalBytes)
        }
    }
}
