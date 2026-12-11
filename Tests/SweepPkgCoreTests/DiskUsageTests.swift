import Foundation
import SweepPkgCore
import Testing
#if os(Linux)
import Glibc
#else
import Darwin
#endif

private struct DiskFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func path(_ relative: String) -> String { root.appendingPathComponent(relative).path }

    func write(_ name: String, data: Data = Data(repeating: 65, count: 8192)) throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func bytes(_ paths: String...) throws -> Int64 {
        try paths.reduce(0) { total, name in
            var info = stat()
            let status = lstat(path(name), &info)
            try #require(status == 0)
            return total + Int64(info.st_blocks) * 512
        }
    }

    func clean() { try? FileManager.default.removeItem(at: root) }

    func package(_ name: String, _ provider: String, _ relative: String?, version: String = "1") -> Package {
        Package(name: name, version: version, providerID: provider, installPath: relative.map(path),
                environmentId: "env", environmentLabel: "local", instanceId: provider + "/" + name)
    }

    func scan(_ provider: String, _ packages: [Package], envRoot: String? = nil) -> PackageScanResult {
        PackageScanResult(providerID: provider, displayName: provider.uppercased(), status: .ok, packages: packages,
                          environments: [EnvironmentScanResult(id: "env", label: "local", kind: .custom, executablePath: "",
                                                               rootPath: envRoot.map(path), status: .ok)])
    }
}

private func analyze(_ results: [PackageScanResult], dependencies: [String: [String]] = [:], warnings: [String] = []) async -> DiskUsageReport {
    let metadata = DependencyCollectionResult(byInstanceId: dependencies.mapValues { PackageDependencyInfo(directDependencies: $0) })
    return await DiskUsageAnalyzer.analyze(results: results, graph: DependencyGraph(results: results, metadata: metadata), warnings: warnings)
}

struct DiskUsageTests {
    @Test func walkingCountsAllocatedBlocksAndNeverFollowsLinks() async throws {
        let disk = try DiskFixture()
        defer { disk.clean() }
        try disk.write("pkg/sub/data")
        try disk.write("outside/other")
        try #require(link(disk.path("pkg/sub/data"), disk.path("pkg/alias")) == 0)
        try #require(symlink(disk.path("outside"), disk.path("pkg/outside")) == 0)
        try #require(symlink("..", disk.path("pkg/sub/cycle")) == 0)
        let expected = try disk.bytes("pkg", "pkg/sub", "pkg/sub/data", "pkg/outside", "pkg/sub/cycle")
        #expect(try disk.bytes("pkg/sub/data") > 0)
        let providers = ["uv_tool", "homebrew_cask", "homebrew_formula", "gem", "npm"]
        let scans = providers.map { disk.scan($0, [disk.package("example", $0, "pkg")]) }
        let report = await analyze(scans)
        #expect(report.summary.totalBytes == expected)
        #expect(report.summary.measuredPackages == 5)
        #expect(report.byProvider.map(\.provider) == providers)
        #expect(report.byProvider.allSatisfy { $0.totalBytes == expected })
        #expect(report.packages.allSatisfy { $0.ownBytes == expected && !$0.estimated })
        let rootLink = Package(name: "link", version: "1", providerID: "npm", installPath: disk.path("pkg/outside") + "/")
        let linkReport = await analyze([disk.scan("npm", [rootLink])])
        #expect(try linkReport.packages.first?.ownBytes == disk.bytes("pkg/outside"))
    }

    @Test func pipRecordQuotesModuleNamesAndEnvironmentBoundary() async throws {
        let disk = try DiskFixture()
        defer { disk.clean() }
        let site = "env/lib/site-packages"
        let pillow = site + "/pillow-10.0.0.dist-info"
        let six = site + "/six.dist-info"
        let module = site + "/PIL/a,\"b\"\n.py"
        try disk.write(module)
        try disk.write(site + "/six.py")
        try disk.write("env/bin/tool")
        try disk.write("env-other/foreign")
        try #require(symlink(disk.path("env-other"), disk.path(site + "/escape")) == 0)
        let csv = [
            "\"PIL/a,\"\"b\"\"\n.py\",hash,5", "PIL/missing.py,,", "../../bin/tool,,", "../../bin/tool,,",
            "pillow-10.0.0.dist-info/RECORD,,", "../../../env-other/foreign,,", "escape/foreign,,",
            disk.path("env-other/foreign") + ",,"
        ].joined(separator: "\r\n")
        try disk.write(pillow + "/RECORD", data: Data(csv.utf8))
        try disk.write(six + "/METADATA", data: Data("Name: Six\nVersion: 1\n".utf8))
        try disk.write(six + "/RECORD", data: Data("six.py,,\nsix.dist-info/RECORD,,\nsix.dist-info/METADATA,,\n".utf8))
        let packages = [disk.package("Pillow", "pip", site, version: "10.0.0"), disk.package("six", "pip", site)]
        let report = await analyze([disk.scan("pip", packages, envRoot: "env")])
        let expected = try disk.bytes(module, pillow, pillow + "/RECORD", "env/bin/tool")
        #expect(report.packages.first { $0.name == "Pillow" }?.ownBytes == expected)
        #expect(try report.packages.first { $0.name == "six" }?.ownBytes == disk.bytes(site + "/six.py", six, six + "/RECORD", six + "/METADATA"))
        #expect(report.packages.allSatisfy { !$0.estimated })
        let unrelatedRoot = await analyze([disk.scan("pip", packages, envRoot: "env-other")])
        #expect(try unrelatedRoot.packages.first { $0.name == "Pillow" }?.ownBytes == expected - disk.bytes("env/bin/tool"))
    }

    @Test func pipMissingRecordEstimatesOnlyMatchingVersionAndModule() async throws {
        let disk = try DiskFixture()
        defer { disk.clean() }
        try disk.write("site/my_project/__init__.py")
        try disk.write("site/MY_Project-1.dist-info/METADATA")
        try disk.write("site/my_project-2.dist-info/other")
        let report = await analyze([disk.scan("pip", [disk.package("my.Project", "pip", "site"), disk.package("absent", "pip", "site")])])
        let record = try #require(report.packages.first)
        #expect(record.estimated)
        #expect(try record.ownBytes == disk.bytes("site/my_project", "site/my_project/__init__.py",
                                                 "site/MY_Project-1.dist-info", "site/MY_Project-1.dist-info/METADATA"))
        #expect(report.summary.measuredPackages == 1 && report.summary.unknownPackages == 1)
    }

    @Test func cargoAttributesOnlyBinariesListedForInstalledVersion() async throws {
        let disk = try DiskFixture()
        defer { disk.clean() }
        try disk.write("cargo/bin/tool")
        try disk.write("cargo/bin/helper")
        try disk.write("cargo/bin/unrelated")
        let manifest = #"{"installs":{"crate 1 (registry+x)":{"bins":["tool","helper","tool"]},"crate 10 (registry+y)":{"bins":["unrelated"]}}}"#
        try disk.write("cargo/.crates2.json", data: Data(manifest.utf8))
        let packages = [disk.package("crate", "cargo", nil), disk.package("missing", "cargo", nil)]
        let report = await analyze([disk.scan("cargo", packages, envRoot: "cargo")])
        #expect(try report.packages.first?.ownBytes == disk.bytes("cargo/bin/tool", "cargo/bin/helper"))
        #expect(report.packages.last?.ownBytes == nil)
        #expect(report.summary.measuredPackages == 1 && report.summary.unknownPackages == 1)
        let noManifest = await analyze([disk.scan("cargo", packages, envRoot: "cargo/bin")])
        #expect(noManifest.summary.unknownPackages == 2)
    }

    @Test func diamondAccountsForExclusiveAndSharedFiles() async throws {
        let disk = try DiskFixture()
        defer { disk.clean() }
        let packages = try ["A", "B", "C", "D"].map { name in
            try disk.write(name + "/file")
            return disk.package(name, "gem", name)
        }
        let scan = disk.scan("gem", packages)
        let edges = ["gem/A": ["C", "D"], "gem/B": ["C"]]
        let report = await analyze([scan], dependencies: edges)
        let records = Dictionary(uniqueKeysWithValues: report.packages.map { ($0.name, $0) })
        let a = try disk.bytes("A", "A/file")
        let b = try disk.bytes("B", "B/file")
        let c = try disk.bytes("C", "C/file")
        let d = try disk.bytes("D", "D/file")
        #expect(records["A"]?.ownBytes == a)
        #expect(records["A"]?.exclusiveBytes == a + d && records["A"]?.sharedBytes == c)
        #expect(records["A"]?.closureBytes == a + d + c)
        #expect(records["B"]?.exclusiveBytes == b && records["B"]?.sharedBytes == c)
        #expect(records["B"]?.closureBytes == b + c)
        #expect(records["C"]?.exclusiveBytes == 0 && records["C"]?.sharedBytes == c)
        #expect(records["C"]?.closureBytes == c)
        #expect(report.summary.totalBytes == a + b + c + d)
        #expect(report.byProvider.first?.totalBytes == report.summary.totalBytes)

        try #require(link(disk.path("C/file"), disk.path("A/shared-link")) == 0)
        let linked = await analyze([scan], dependencies: edges)
        let linkedA = try #require(linked.packages.first { $0.name == "A" })
        #expect(try linkedA.ownBytes == disk.bytes("A", "A/file", "A/shared-link"))
        #expect(try linkedA.exclusiveBytes == disk.bytes("A", "A/file") + d)
        #expect(linkedA.sharedBytes == c)
        #expect(try linkedA.closureBytes == disk.bytes("A", "A/file") + c + d)
    }

    @Test func sizeSortRanksBySelectedMetricBeforeTakingTop() async throws {
        let disk = try DiskFixture()
        defer { disk.clean() }
        let packages = try [("A", 32), ("B", 128), ("C", 256), ("D", 16)].map { name, kib in
            try disk.write(name, data: Data(repeating: 65, count: kib * 1024))
            return disk.package(name, "gem", name)
        }
        let report = await analyze([disk.scan("gem", packages)], dependencies: ["gem/A": ["C"], "gem/D": ["C"]])
        for (metric, expected) in [(SizeSortMetric.own, ["C", "B"]), (.exclusive, ["B", "A"]), (.closure, ["A", "D"])] {
            let document = SizeDocument(report: report, sort: metric, top: 2)
            #expect(document.packages.map(\.name) == expected)
            #expect(document.sortBy == metric.rawValue)
        }
    }

    @Test func sizeQueryUsesProviderNameRulesAndPreservesFullTotals() async throws {
        let disk = try DiskFixture()
        defer { disk.clean() }
        try disk.write("data")
        let scans = [
            disk.scan("npm", [disk.package("Demo.Tool", "npm", "data"), disk.package("demo-tool-extra", "npm", "data")]),
            disk.scan("pip", [disk.package("Demo._Tool", "pip", nil)])
        ]
        let report = await analyze(scans)
        let document = SizeDocument(report: report, query: "DEMO-TOOL", sort: .exclusive, top: 1)
        #expect(document.packages.map(\.name) == ["Demo._Tool"])
        #expect(SizeDocument(report: report, query: "DEMO.TOOL").packages.map(\.provider) == ["npm", "pip"])
        #expect(document.summary == report.summary && document.byProvider == report.byProvider)
        let json = try #require(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(document)) as? [String: Any])
        #expect(json["query"] as? String == "DEMO-TOOL" && json["sortBy"] as? String == "exclusive")
    }

    @Test func sizeDocumentTopRetainsTotalsWarningsAndStableOrder() async throws {
        let disk = try DiskFixture()
        defer { disk.clean() }
        try disk.write("data")
        let scans = [
            disk.scan("npm", [disk.package("z", "npm", "data"), disk.package("A", "npm", "data"), disk.package("missing", "npm", nil)]),
            disk.scan("gem", [disk.package("tool", "gem", "data"), disk.package("missing", "gem", "absent")])
        ]
        let report = await analyze(scans, warnings: ["partial metadata"])
        #expect(report.packages.map(\.name) == ["tool", "A", "z", "missing", "missing"])
        #expect(report.packages.suffix(2).allSatisfy { $0.sizeUnavailable == true && $0.ownBytes == nil && $0.closureBytes == nil })
        #expect(report.byProvider.map(\.packageCount) == [3, 2])
        let document = SizeDocument(report: report, top: 1, generatedAt: "test")
        let json = try #require(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(document)) as? [String: Any])
        #expect(Set(json.keys) == ["schemaVersion", "kind", "generatedAt", "tool", "summary", "warnings", "byProvider", "packages", "sortBy"])
        #expect(json["schemaVersion"] as? Int == SweepPkgSchema.currentVersion)
        #expect(json["sortBy"] as? String == "own")
        #expect(json["kind"] as? String == "size" && json["generatedAt"] as? String == "test")
        #expect(json["warnings"] as? [String] == ["partial metadata"])
        #expect(try json["summary"] as? [String: Int64] == ["totalBytes": disk.bytes("data"), "measuredPackages": 3, "unknownPackages": 2])
        let providers = try #require(json["byProvider"] as? [[String: Any]])
        #expect(providers.compactMap { $0["displayName"] as? String } == ["NPM", "GEM"])
        let packages = try #require(json["packages"] as? [[String: Any]])
        #expect(packages.count == 1)
        #expect(Set(packages[0].keys) == ["provider", "environment", "environmentLabel", "name", "version",
                                           "instanceId", "installPath", "ownBytes", "exclusiveBytes", "sharedBytes", "closureBytes", "estimated"])
        #expect(packages[0]["name"] as? String == "tool")
        #expect(SizeDocument(report: report, top: 0).packages.isEmpty)
        #expect(SizeDocument(report: report).packages == report.packages)
    }
}
