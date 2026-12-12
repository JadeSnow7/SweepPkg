import Foundation
@testable import SweepPkgCore
import Testing

private func scan(_ provider: String, _ packages: [Package] = [], environments: [EnvironmentScanResult] = []) -> PackageScanResult {
    .init(providerID: provider, displayName: provider, status: .ok, packages: packages,
          executablePath: "/tools/" + provider, environments: environments)
}

private func package(_ provider: String, _ name: String, env: String? = nil, path: String? = nil) -> Package {
    .init(name: name, version: "1", providerID: provider, installPath: path, environmentId: env)
}

private func requirement(_ provider: String, _ name: String, path: String? = nil) -> ManifestPackage {
    .init(provider: provider, name: name, version: "2", environmentPath: path, environmentLabel: nil)
}

struct ManifestTests {
    @Test func selectionAcrossAllProvidersAndPortablePaths() throws {
        let home = "/Users/example"
        let venv = home + "/project/.venv"
        let python = EnvironmentScanResult(id: "py", label: "venv", kind: .venv, executablePath: venv + "/bin/python3",
                                           rootPath: venv, status: .ok)
        let entries = [RegistryEntry(id: "ws", kind: .workspace, path: home + "/project", label: "project", addedAt: ""),
                       RegistryEntry(id: "env", kind: .python, path: venv, label: "project/.venv", addedAt: "")]
        let formula = package("homebrew_formula", "requested"), lib = package("homebrew_formula", "library")
        let gem = package("gem", "top-gem", path: "/gems/top"), pip = package("pip", "top-pip", env: "py")
        var stdlib = package("gem", "default-gem", path: "/gems/default-gem")
        stdlib.isDefaultGem = true
        let scans = [
            scan("homebrew_formula", [lib, formula, package("homebrew_formula", "orphan")]),
            scan("homebrew_cask", [package("homebrew_cask", "app")]), scan("cargo", [package("cargo", "binary")]),
            scan("uv_tool", [package("uv_tool", "tool")]),
            scan("npm", ["npm", "corepack", "@scope/pkg"].map { package("npm", $0) }),
            scan("gem", [gem, stdlib, package("gem", "dep", path: "/gems/dep"), package("gem", "ruby"),
                         package("gem", "bundled", path: "/gems/specifications/default/bundled.gemspec")]),
            scan("pip", [pip, package("pip", "system-pip", env: "system")] +
                 ["pip", "setuptools", "wheel", "dependency"].map { package("pip", $0, env: "py") }, environments: [python]),
        ]
        let metadata = DependencyCollectionResult(byInstanceId: [
            formula.analysisKey: .init(directDependencies: [lib.name], installedOnRequest: true),
            lib.analysisKey: .init(directDependencies: [], installedOnRequest: false),
            package("homebrew_formula", "orphan").analysisKey: .init(directDependencies: [], installedOnRequest: false),
            gem.analysisKey: .init(directDependencies: ["dep"]), pip.analysisKey: .init(directDependencies: ["dependency"]),
        ])
        let explicit = ManifestExporter.export(results: scans, metadata: metadata, registeredEntries: entries, homeDir: home)
        #expect(explicit.selectionMode == .explicit)
        #expect(explicit.packages.map(\.name) == ["binary", "top-gem", "app", "requested", "@scope/pkg", "top-pip", "tool"])
        #expect(explicit.environments.map(\.path) == ["~/project/.venv", "~/project"])
        #expect(explicit.packages.first { $0.provider == "pip" }?.environmentPath == "~/project/.venv")
        #expect(!String(decoding: try SweepPkgJSON.encode(explicit), as: UTF8.self).contains(home))
        let all = ManifestExporter.export(results: scans, metadata: metadata, registeredEntries: entries, includeAll: true, homeDir: home)
        #expect(all.selectionMode == .all)
        #expect(all.packages.count == scans.flatMap(\.packages).count)
        let fallback = ManifestExporter.export(results: [scans[0]], metadata: .init(byInstanceId: [
            formula.analysisKey: .init(directDependencies: [lib.name]),
        ]), registeredEntries: [])
        #expect(fallback.packages.map(\.name) == ["orphan", "requested"])
        #expect(fallback.warnings.count == 1)
    }

    @Test func storeValidatesBeforeReplacingAndRejectsInvalidInput() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("nested/manifest.json")
        let good = ManifestDocument(selectionMode: .explicit, environments: [], packages: [requirement("npm", "@scope/tool")], warnings: [])
        try ManifestStore.save(good, to: file)
        let original = try Data(contentsOf: file)
        let bad = ManifestDocument(selectionMode: .all, environments: [], packages: [requirement("npm", "-rf")], warnings: [])
        #expect(throws: ManifestError.self) { try ManifestStore.save(bad, to: file) }
        #expect(try Data(contentsOf: file) == original)
        let openReader = try FileHandle(forReadingFrom: file)
        try ManifestStore.save(.init(selectionMode: .all, environments: [], packages: [], warnings: []), to: file)
        #expect(try openReader.readToEnd() == original)
        try openReader.close()
        #expect(try ManifestStore.load(from: file).selectionMode == .all)
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) == ["manifest.json"])
        let object = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        func write(_ changed: [String: Any]) throws { try JSONSerialization.data(withJSONObject: changed).write(to: file) }
        try write(object.merging(["schemaVersion": 3]) { _, new in new })
        do { _ = try ManifestStore.load(from: file); Issue.record("Accepted schema 3") } catch ManifestError.unsupportedSchemaVersion(3) {}
        try write(object.merging(["kind": "snapshot"]) { _, new in new })
        do { _ = try ManifestStore.load(from: file); Issue.record("Accepted snapshot") } catch ManifestError.unexpectedKind("snapshot") {}
        for (field, badValue) in [("provider", "other"), ("name", "-rf"), ("name", "../pkg"), ("name", "a\0b"),
                                  ("version", "-f"), ("version", "1\n2"), ("version", "file:local"), ("version", "file:../local"),
                                  ("environmentPath", "~/../usr/bin"), ("environmentPath", "relative"), ("environmentPath", "/two paths")] {
            var row = ["name": "ok", "version": "1", "provider": "npm"]
            row[field] = badValue
            try write(object.merging(["packages": [row]]) { _, new in new })
            #expect(throws: ManifestError.self) { try ManifestStore.load(from: file) }
        }
        try Data("{broken".utf8).write(to: file)
        #expect(throws: ManifestError.self) { try ManifestStore.load(from: file) }
        #expect(throws: ManifestError.self) { try ManifestStore.load(from: dir.appendingPathComponent("absent")) }
    }

    @Test func plannerScopesChecksAndBuildsNativeSteps() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let venv = home.appendingPathComponent("venv")
        let bin = venv.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let python = bin.appendingPathComponent("python3")
        try Data().write(to: python)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path)
        let env = EnvironmentScanResult(id: "py", label: "project", kind: .venv, executablePath: python.path, rootPath: venv.path, status: .ok)
        let scans = [scan("pip", [package("pip", "dependency", env: "py")], environments: [env]),
                     scan("npm", [package("npm", "old")]), scan("cargo"), scan("homebrew_cask")]
        let packages = [ManifestPackage(provider: "pip", name: "dependency", version: "1", environmentPath: "~/venv", environmentLabel: nil),
                        requirement("npm", "old"), requirement("cargo", "missing"), requirement("homebrew_cask", "app"),
                        requirement("pip", "missing", path: "~/venv"), requirement("pip", "dependency", path: "~/other")]
        let environments = ["venv", "other"].map { ManifestEnvironment(id: $0, kind: .python, path: "~/" + $0, label: $0) }
        let manifest = ManifestDocument(selectionMode: .explicit, environments: environments, packages: packages, warnings: [])
        let check = try await ManifestPlanner.check(manifest, file: "manifest.json", results: scans, homeDir: home.path)
        #expect(check.summary.satisfied == 1 && check.summary.missing == 3 && check.summary.versionMismatch == 1)
        #expect(check.summary.missingEnvironments == 1 && check.plan.summary.blockedSteps == 1)
        #expect(check.environments.map(\.status) == [.missing, .present])
        #expect(check.plan.steps.first { $0.provider == "npm" } == nil)
        #expect(check.plan.steps.first { $0.provider == "cargo" }?.arguments == ["install", "missing"])
        let blocked = try #require(check.plan.steps.first { $0.safety == .blocked })
        #expect(blocked.executable == nil && blocked.reasons.first?.contains("~/other") == true)
        let pinned = try await ManifestPlanner.check(manifest, file: "manifest.json", results: scans, upgradeMismatch: true,
                                                      pinVersions: true, homeDir: home.path)
        #expect(pinned.plan.steps.first { $0.provider == "npm" }?.arguments == ["update", "-g", "old"])
        #expect(pinned.plan.steps.first { $0.provider == "cargo" }?.arguments == ["install", "missing", "--version", "2"])
        #expect(pinned.plan.steps.first { $0.executable == python.path }?.arguments == ["-m", "pip", "install", "missing==2"])
        #expect(pinned.plan.steps.first { $0.provider == "homebrew_cask" }?.arguments == ["install", "--cask", "app"])
        #expect(pinned.warnings.contains { $0.contains("Homebrew") })
    }

    @Test func auditedApplyCapturesNativeInstall() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let runner = ManifestCargo()
        let manifest = ManifestDocument(selectionMode: .explicit, environments: [], packages: [requirement("cargo", "tool")], warnings: [])
        let before = try await ManifestPlanner.check(manifest, file: "manifest.json", results: [await runner.inventory()])
        let executor = OperationExecutor(runner: runner, auditor: OperationAuditor(directory: dir) {
            SnapshotDocument(scope: ["cargo"], providers: [ProviderScanRecord(await runner.inventory())])
        })
        let receipt = try await executor.apply(before.plan)
        #expect(receipt.status == .succeeded && receipt.audit?.diffSummary.added == 1)
        let audit = try #require(receipt.audit)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: audit.auditDir)) == ["before.json", "after.json", "receipt.json"])
        let after = try await ManifestPlanner.check(manifest, file: "manifest.json", results: [await runner.inventory()])
        #expect(after.summary.satisfied == 1 && after.plan.steps.isEmpty)
    }
}

private actor ManifestCargo: CommandRunning {
    var installed = false
    func inventory() -> PackageScanResult {
        let packages = installed ? [Package(name: "tool", version: "2", providerID: "cargo", environmentId: "cargo-env")] : []
        let env = EnvironmentScanResult(id: "cargo-env", label: "cargo", kind: .default, executablePath: "/tools/cargo",
                                        status: .ok, packages: packages)
        return scan("cargo", packages, environments: [env])
    }
    func run(executable: String, arguments: [String], environment: [String: String]) -> CommandResult {
        #expect(executable == "/tools/cargo" && arguments == ["install", "tool"])
        installed = true
        return .init(exitCode: 0, terminationStatus: 0, stdout: Data(), stderr: Data(), stdoutTruncated: false,
                     stderrTruncated: false, outputMayBeIncomplete: false, reason: .exit)
    }
}
