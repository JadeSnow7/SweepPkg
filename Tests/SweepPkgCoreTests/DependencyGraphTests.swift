import Foundation
import SweepPkgCore
import Testing

private struct FixtureRunner: CommandRunning {
    let results: [String: CommandResult]

    init(_ results: [String: CommandResult] = [:]) {
        self.results = results
    }

    func run(executable: String, arguments: [String], environment: [String: String]) async -> CommandResult {
        #expect(environment == ToolLocator.packageFinderEnvironment)
        #expect(results[executable] != nil, "Unexpected command: \(executable)")
        switch executable {
        case "/tools/brew": #expect(arguments == ["info", "--json=v2", "--installed"])
        case "/tools/gem": #expect(arguments == ["dependency", "--local"])
        default: Issue.record("Unexpected executable: \(executable)")
        }
        return results[executable] ?? Self.output(code: 1)
    }

    static func output(_ data: Data = Data(), code: Int32 = 0, reason: TerminationReason = .exit,
                       truncated: Bool = false, incomplete: Bool = false) -> CommandResult {
        CommandResult(exitCode: code, terminationStatus: nil, stdout: data, stderr: Data(),
                      stdoutTruncated: truncated, stderrTruncated: false, outputMayBeIncomplete: incomplete, reason: reason)
    }
}

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private func package(_ name: String, _ provider: String, version: String = "1", env: String? = nil,
                     path: String? = nil, id: String? = nil) -> Package {
    Package(name: name, version: version, providerID: provider, installPath: path,
            environmentId: env, environmentLabel: env, instanceId: id)
}

private func scan(_ provider: String, _ packages: [Package], executable: String? = nil) -> PackageScanResult {
    PackageScanResult(providerID: provider, displayName: provider, status: .ok, packages: packages, executablePath: executable)
}

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ text: String, at file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: file, atomically: true, encoding: .utf8)
}

struct DependencyGraphTests {
    @Test func namesAndInstanceKeys() {
        #expect(PackageNameNormalizer.pep503("A.-__b.C") == "a-b-c")
        #expect(PackageNameNormalizer.crossEcosystem("A.-__b.C") == "a.-b.c")
        #expect(package("N", "pip").analysisKey == "pip::::N::1")
        #expect(package("N", "pip", env: "venv").analysisKey == "pip::venv::N::1")
        #expect(package("N", "pip", id: "given").analysisKey == "given")
    }

    @Test func brewMatchesInstalledVersionsAndUsesOnlyDirectDependencies() async throws {
        let packages = (1...4).map { package("shell", "homebrew_formula", version: "\($0).0") }
        let runner = FixtureRunner(["/tools/brew": FixtureRunner.output(try fixture("brew-info.json"))])
        let result = await DependencyCollector(runner: runner).collect(for: [scan("homebrew_formula", packages, executable: "/tools/brew")])
        #expect(result.warnings.isEmpty)
        #expect(packages.compactMap { result.byInstanceId[$0.analysisKey] } == [
            PackageDependencyInfo(directDependencies: ["old"], installedOnRequest: false),
            PackageDependencyInfo(directDependencies: ["current"], installedOnRequest: true),
            PackageDependencyInfo(directDependencies: ["current"]),
            PackageDependencyInfo(directDependencies: [])
        ])
    }

    @Test func gemMatchesHyphenatedNamesAndSkipsDevelopmentDependencies() async throws {
        let packages = [package("concurrent-ruby", "gem", version: "1.2.0"),
                        package("concurrent-ruby", "gem", version: "1.3.5"), package("logger", "gem", version: "1.6.0")]
        let runner = FixtureRunner(["/tools/gem": FixtureRunner.output(try fixture("gem-dependency.txt"))])
        let result = await DependencyCollector(runner: runner).collect(for: [scan("gem", packages, executable: "/tools/gem")])
        #expect(result.warnings.isEmpty)
        #expect(packages.compactMap { result.byInstanceId[$0.analysisKey]?.directDependencies } == [["old-helper"], ["logger"], []])
    }

    @Test func commandFailuresWarnAndCollectionContinues() async throws {
        let brew = package("shell", "homebrew_formula", version: "1.0")
        let gem = package("logger", "gem", version: "1.6.0")
        let data = try fixture("brew-info.json")
        for failure in [FixtureRunner.output(data, code: 1), FixtureRunner.output(data, reason: .timeout),
                        FixtureRunner.output(data, truncated: true), FixtureRunner.output(data, incomplete: true),
                        FixtureRunner.output(Data("invalid".utf8))] {
            let runner = FixtureRunner(["/tools/brew": failure, "/tools/gem": FixtureRunner.output(try fixture("gem-dependency.txt"))])
            let result = await DependencyCollector(runner: runner).collect(for: [
                scan("homebrew_formula", [brew], executable: "/tools/brew"), scan("gem", [gem], executable: "/tools/gem")
            ])
            #expect(result.warnings.count == 1 && result.warnings.first?.contains("homebrew_formula") == true)
            #expect(result.byInstanceId == [gem.analysisKey: PackageDependencyInfo(directDependencies: [])])
        }
    }

    @Test func pipReadsOnlyHeadersAndMatchesVersionsWithinEachDirectory() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a/site-packages")
        let b = root.appendingPathComponent("b/site-packages")
        let headers = """
        Name: My.Project
        Version: 1
        Requires-Dist:
            PyYAML (>= 6)
        Requires-Dist: typing_extensions[extra]>=3; python_version < "4"
        Requires-Dist: typing.extensions
        Requires-Dist: pytest; extra == "dev"
        Requires-Dist: coverage; (extra!="test")
        Requires-Dist: folded;
            python_version >= "3" and extra=="dev"
        Requires-Dist: other; sys_platform == "extra"
        Requires-Dist: another; os_name == "has_extra"

        Requires-Dist: body-example
        """
        try write(headers.replacingOccurrences(of: "\n", with: "\r\n"), at: a.appendingPathComponent("my_PROJECT-1.dist-info/METADATA"))
        try write("Name: my-project\nVersion: 2\nRequires-Dist: newer", at: a.appendingPathComponent("my_project-2.dist-info/METADATA"))
        try write("Name: my_project\nVersion: 1.0\nRequires-Dist: separate", at: b.appendingPathComponent("my_project.dist-info/METADATA"))
        let first = package("MY-project", "pip", env: "a", path: a.path)
        let second = package("my_project", "pip", version: "2", env: "a", path: a.path)
        let mismatch = package("my_project", "pip", version: "3", env: "a", path: a.path)
        let fallback = package("my-project", "pip", env: "b", path: b.path)
        let result = await DependencyCollector(runner: FixtureRunner()).collect(for: [scan("pip", [first, second, mismatch, fallback])])
        #expect(result.byInstanceId[first.analysisKey]?.directDependencies == ["another", "other", "pyyaml", "typing-extensions"])
        #expect(result.byInstanceId[second.analysisKey]?.directDependencies == ["newer"])
        #expect(result.byInstanceId[mismatch.analysisKey] == nil)
        #expect(result.byInstanceId[fallback.analysisKey]?.directDependencies == ["separate"])
        #expect(result.warnings.count == 1)
    }

    @Test func npmReadsDependencyKeysAndSkipsBadManifests() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(#"{"dependencies":{"z":"2","@types/node":"*"},"devDependencies":{"dev":"*"}}"#,
                  at: root.appendingPathComponent("good/package.json"))
        try write("{}", at: root.appendingPathComponent("empty/package.json"))
        try write(#"{"dependencies":{},}"#, at: root.appendingPathComponent("invalid/package.json"))
        let packages = ["good", "empty", "invalid", "missing"].map { package($0, "npm", path: root.appendingPathComponent($0).path) }
        let skipped = ["homebrew_cask", "cargo", "uv_tool"].map { scan($0, [package("skip", $0)]) }
        let result = await DependencyCollector(runner: FixtureRunner()).collect(for: skipped + [scan("npm", packages)])
        #expect(result.byInstanceId == [
            packages[0].analysisKey: PackageDependencyInfo(directDependencies: ["@types/node", "z"]),
            packages[1].analysisKey: PackageDependencyInfo(directDependencies: [])
        ])
        #expect(result.warnings.count == 2)
    }

    @Test func edgesStayInTheirEnvironmentAndProvider() {
        let parent = package("Project", "pip", env: "A", path: "/site", id: "p")
        let local = package("my.Library", "pip", env: "A", id: "local")
        let foreign = package("my-library", "pip", env: "B", id: "foreign")
        let elsewhere = package("elsewhere", "pip", env: "B")
        let npm = package("npm-only", "npm", env: "A")
        let result = [scan("pip", [parent, foreign, local, elsewhere]), scan("npm", [npm])]
        let metadata = DependencyCollectionResult(byInstanceId: [
            "p": PackageDependencyInfo(directDependencies: ["my__library", "Project", "elsewhere", "npm-only"], installedOnRequest: true)
        ])
        let graph = DependencyGraph(results: result, metadata: metadata)
        #expect(graph.edgeCount == 1)
        #expect(graph.directDependencies(of: "p").map(\.id) == ["local"])
        #expect(graph.unresolvedDependencies(of: "p") == ["elsewhere", "npm-only"])
        #expect(graph.matchingNodes(named: "mY_.Library").map(\.id) == ["foreign", "local"])
        #expect(graph.directDependents(of: "foreign").isEmpty)
        let node = graph.node(id: "p")
        #expect(node?.environmentLabel == "A" && node?.installPath == "/site" && node?.installedOnRequest == true)
        #expect(node?.declaredDependencies == ["Project", "elsewhere", "my__library", "npm-only"])
    }

    @Test func exactSpellingPrecedesCaseInsensitiveFallback() {
        for provider in ["homebrew_formula", "gem", "npm"] {
            let packages = [package("A", provider, id: "a"), package("Lib", provider, id: "upper"),
                            package("lib", provider, id: "lower"), package("helper", provider, id: "helper"),
                            package("Lib", provider, version: "2", id: "v2")]
            let graph = DependencyGraph(results: [scan(provider, packages)], metadata: DependencyCollectionResult(byInstanceId: [
                "a": PackageDependencyInfo(directDependencies: ["Lib", "HELPER"])
            ]))
            #expect(graph.directDependencies(of: "a").map(\.id) == ["helper", "upper", "v2"])
            #expect(graph.matchingNodes(named: "LIB").map(\.id) == ["lower", "upper", "v2"])
        }
    }

    private func graph(_ declarations: [String: [String]]) -> DependencyGraph {
        let packages = declarations.keys.map { package($0, "gem", id: $0) }
        return DependencyGraph(results: [scan("gem", packages)], metadata: DependencyCollectionResult(
            byInstanceId: declarations.mapValues { PackageDependencyInfo(directDependencies: $0) }
        ))
    }

    @Test func sharedDependencyDiamond() {
        let graph = graph(["A": ["C", "D"], "B": ["C"], "C": [], "D": []])
        #expect(graph.nodes.map(\.id) == ["A", "B", "C", "D"])
        #expect(graph.edgeCount == 3)
        #expect(graph.leaves().map(\.id) == ["A", "B"])
        #expect(graph.exclusiveNodeIDs(for: "A") == ["A", "D"])
        #expect(graph.exclusiveNodeIDs(for: "B") == ["B"])
        #expect(graph.exclusiveNodeIDs(for: "C").isEmpty)
        #expect(graph.removalImpact(of: "C")?.directDependents.map(\.id) == ["A", "B"])
        #expect(graph.removalImpact(of: "C")?.totalAffected == 2)
        #expect(graph.removalImpact(of: "A")?.isSafeToRemove == true)
        #expect(graph.removalImpact(of: "unknown") == nil && graph.exclusiveNodeIDs(for: "unknown").isEmpty)
    }

    @Test func depsQueryEncodesResolvedNamesAndUnresolvedDeclarations() throws {
        let packages = [
            package("app", "gem", id: "app"), package("client", "gem", id: "client"),
            package("lib", "gem", id: "lib"), package("base", "gem", id: "base1"),
            package("base", "gem", version: "2", id: "base2"), package("runtime", "gem", id: "runtime")
        ]
        let graph = DependencyGraph(results: [scan("gem", packages)], metadata: .init(byInstanceId: [
            "app": .init(directDependencies: ["client"]), "client": .init(directDependencies: ["lib"]),
            "lib": .init(directDependencies: ["base", "missing"], installedOnRequest: false),
            "base2": .init(directDependencies: ["runtime"])
        ]))
        let document = DepsDocument(graph: graph, query: "LIB", warnings: ["partial"], generatedAt: "now",
                                    tool: ToolInfo(name: "fixture", version: "1"))
        let json = try #require(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(document)) as? [String: Any])
        #expect(Set(json.keys) == ["schemaVersion", "kind", "generatedAt", "tool", "query", "summary", "warnings", "matches"])
        #expect(json["schemaVersion"] as? Int == 2 && json["kind"] as? String == "deps")
        #expect(json["generatedAt"] as? String == "now" && json["query"] as? String == "LIB")
        #expect(json["tool"] as? [String: String] == ["name": "fixture", "version": "1"])
        #expect(json["summary"] as? [String: Int] == ["totalPackages": 6, "totalEdges": 5, "leafCount": 1])
        #expect(json["warnings"] as? [String] == ["partial"])
        let rows = try #require(json["matches"] as? [[String: Any]])
        let row = try #require(rows.first)
        #expect(rows.count == 1 && row["instanceId"] as? String == "lib")
        #expect(row["name"] as? String == "lib" && row["provider"] as? String == "gem" && row["version"] as? String == "1")
        #expect(row["environment"] == nil && row["environmentLabel"] == nil)
        #expect(row["installedOnRequest"] as? Bool == false && row["isSafeToRemove"] as? Bool == false)
        #expect(row["directDependencies"] as? [String] == ["base"])
        #expect(row["transitiveDependencies"] as? [String] == ["base", "runtime"])
        #expect(row["unresolvedDependencies"] as? [String] == ["missing"])
        #expect(row["directDependentCount"] as? Int == 1 && row["transitiveDependentCount"] as? Int == 2)
        #expect(row["directDependents"] as? [String] == ["client"])
        #expect(row["transitiveDependents"] as? [String] == ["app", "client"])
        #expect(DepsDocument(graph: graph, query: "BASE").matches?.map(\.instanceId) == ["base1", "base2"])
        #expect(DepsDocument(graph: graph, query: "missing").matches == [])
    }

    @Test func depsLeavesEncodeOnlyTopLevelInstances() throws {
        let packages = ["tool", "shared", "app"].map { package($0, "npm", env: "A", id: $0) }
        let graph = DependencyGraph(results: [scan("npm", packages)], metadata: .init(byInstanceId: [
            "app": .init(directDependencies: ["shared"], installedOnRequest: true),
            "tool": .init(directDependencies: ["shared"])
        ]))
        let json = try #require(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(DepsDocument(graph: graph))) as? [String: Any])
        #expect(json["matches"] == nil && json["query"] == nil)
        #expect(json["summary"] as? [String: Int] == ["totalPackages": 3, "totalEdges": 2, "leafCount": 2])
        #expect(json["warnings"] as? [String] == [])
        let leaves = try #require(json["leaves"] as? [[String: Any]])
        #expect(leaves.compactMap { $0["instanceId"] as? String } == ["app", "tool"])
        let first = try #require(leaves.first)
        #expect(Set(first.keys) == ["provider", "environment", "environmentLabel", "name", "version", "instanceId",
                                    "installedOnRequest", "directDependencies"])
        #expect(first["environment"] as? String == "A" && first["environmentLabel"] as? String == "A")
        #expect(first["directDependencies"] as? [String] == ["shared"])
        #expect(first["installedOnRequest"] as? Bool == true && leaves.last?["installedOnRequest"] == nil)
    }

    @Test func cyclesAndOutsideConsumersPropagateThroughTheWholeClosure() {
        let isolated = graph(["A": ["B"], "B": ["A"]])
        #expect(isolated.transitiveDependencies(of: "A").map(\.id) == ["B"])
        #expect(isolated.transitiveDependents(of: "A").map(\.id) == ["B"])
        #expect(isolated.exclusiveNodeIDs(for: "A") == ["A", "B"])
        #expect(isolated.leaves().isEmpty)

        let shared = graph(["X": ["A", "D"], "Y": ["B"], "A": ["B"], "B": ["A", "C"], "C": [], "D": []])
        #expect(shared.exclusiveNodeIDs(for: "X") == ["D", "X"])
        #expect(shared.exclusiveNodeIDs(for: "A").isEmpty)
        #expect(shared.transitiveDependencies(of: "X").map(\.id) == ["A", "B", "C", "D"])
        let impact = shared.removalImpact(of: "C")
        #expect(impact?.target.id == "C" && impact?.totalAffected == 4 && impact?.isSafeToRemove == false)
        #expect(impact?.directDependents.map(\.id) == ["B"])
        #expect(impact?.transitiveDependents.map(\.id) == ["A", "B", "X", "Y"])
    }
}
