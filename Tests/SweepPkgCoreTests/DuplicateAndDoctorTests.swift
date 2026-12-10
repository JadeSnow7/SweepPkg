import Foundation
import SweepPkgCore
import Testing

private func scan(_ provider: String, _ packages: [Package] = [], environments: [EnvironmentScanResult] = []) -> PackageScanResult {
    PackageScanResult(providerID: provider, displayName: provider, status: .ok, packages: packages, environments: environments)
}

private func environment(_ executable: String, root: String? = nil) -> EnvironmentScanResult {
    EnvironmentScanResult(id: "venv:1", label: "venv", kind: .venv, executablePath: executable, rootPath: root, status: .ok)
}

private func withDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}

private func json(_ document: some Encodable) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(document)) as? [String: Any])
}

struct DuplicateAndDoctorTests {
    @Test func duplicateGroupsAreOrderedAndOverlappingInstancesCountOnce() throws {
        let pipA = Package(name: "PyYAML", version: "6", providerID: "pip", installPath: "/a/site-packages",
                           environmentId: "a", environmentLabel: "env A", instanceId: "pip-a")
        let pipB = Package(name: "pyyaml", version: "6", providerID: "pip", environmentId: "b", instanceId: "pip-b")
        let brew = ["14", "15"].map { Package(name: "ripgrep", version: $0, providerID: "homebrew_formula") }
        let cargo = Package(name: "ripgrep", version: "15", providerID: "cargo")
        let results = [scan("pip", [pipB, pipA]), scan("homebrew_formula", brew.reversed()), scan("cargo", [cargo])]
        let document = DuplicatesDocument(results: results, generatedAt: "fixed", tool: ToolInfo(version: "test"))
        let groups = document.groups
        #expect(groups == DuplicateAnalyzer.analyze([scan("cargo", [cargo]), scan("homebrew_formula", brew), scan("pip", [pipA, pipB])]))
        #expect(groups.map(\.normalizedName) == ["pyyaml", "ripgrep", "ripgrep"])
        #expect(groups.map(\.reason) == [.crossEnvironment, .multiVersion, .crossEcosystem])
        #expect(groups.map(\.provider) == ["pip", "homebrew_formula", nil])
        #expect(groups.first { $0.provider == "homebrew_formula" }?.instances.map(\.version) == ["14", "15"])
        #expect(groups.last?.instances.map(\.provider) == ["cargo", "homebrew_formula", "homebrew_formula"])
        let encoded = try json(document)
        #expect(encoded["schemaVersion"] as? Int == 2)
        #expect(encoded["kind"] as? String == "duplicates")
        #expect(encoded["generatedAt"] as? String == "fixed")
        #expect(encoded["tool"] as? [String: String] == ["name": "sweep-pkg", "version": "test"])
        #expect(encoded["summary"] as? [String: Int] == [
            "groupCount": 3, "sameEcosystemGroups": 2, "crossEcosystemGroups": 1, "instanceCount": 5
        ])
        let rows = try #require(encoded["groups"] as? [[String: Any]])
        #expect(rows.compactMap { $0["kind"] as? String } == ["same_ecosystem", "same_ecosystem", "cross_ecosystem"])
        #expect(rows.compactMap { $0["reason"] as? String } == ["cross_environment", "multi_version", "cross_ecosystem"])
        #expect(rows.last?["provider"] == nil)
        let first = try #require(rows.first)
        #expect(first["normalizedName"] as? String == "pyyaml")
        #expect(first["provider"] as? String == "pip")
        let instances = try #require(first["instances"] as? [[String: String]])
        #expect(instances.first == ["provider": "pip", "environment": "a", "environmentLabel": "env A",
                                    "name": "PyYAML", "version": "6", "installPath": "/a/site-packages", "instanceId": "pip-a"])
        #expect(instances.last?["installPath"] == nil)
    }

    @Test func duplicateNameRulesDependOnScope() {
        let results = ["pip", "cargo"].map { provider in
            scan(provider, ["My._Pkg", "my-pkg", "my__pkg"].map { Package(name: $0, version: "1", providerID: provider) })
        }
        let groups = DuplicateAnalyzer.analyze(results)
        #expect(groups.map(\.normalizedName) == ["my-pkg", "my-pkg", "my.-pkg"])
        #expect(groups.map { $0.instances.count } == [3, 4, 2])
        #expect(groups.first?.reason == .multiVersion)
    }

    @Test func singletonNamesProduceNoDuplicates() {
        let results = [scan("gem", [Package(name: "logger", version: "1", providerID: "gem")]),
                       scan("pip", [Package(name: "pip", version: "2", providerID: "pip")])]
        let document = DuplicatesDocument(results: results)
        #expect(document.groups.isEmpty)
        #expect(document.summary.instanceCount == 0)
    }

    @Test func tiedGroupNamesSortByProviderAndMissingEnvironmentDoesNotImplyCrossEnvironment() {
        let results = ["pip", "gem"].map { provider in
            scan(provider, [Package(name: "tool", version: "1", providerID: provider),
                            Package(name: "tool", version: "2", providerID: provider, environmentId: "system")])
        }
        let groups = DuplicateAnalyzer.analyze(results)
        #expect(groups.map(\.provider) == ["gem", "pip", nil])
        #expect(groups.map(\.reason) == [.multiVersion, .multiVersion, .crossEcosystem])
    }

    @Test func existingDirectoriesAndSymlinksToExecutableFilesPass() throws {
        try withDirectory { root in
            let file = root.appendingPathComponent("python")
            try Data().write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            let link = root.appendingPathComponent("python3")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            let packages = [Package(name: "pkg", version: "1", providerID: "pip", installPath: root.path),
                            Package(name: "unknown", version: "2", providerID: "pip")]
            let report = BrokenPathChecker.check(results: [scan("pip", packages, environments: [environment(link.path, root: root.path)])])
            #expect(report.issues.isEmpty)
            #expect(report.summary.checkedPackages == 2)
            #expect(report.summary.checkedEnvironments == 1)
            #expect(report.summary.issueCount == 0)
        }
    }

    @Test func danglingLinksToRemovedTargetsTakePriorityForEveryPathRole() throws {
        try withDirectory { root in
            let file = root.appendingPathComponent("file"), directory = root.appendingPathComponent("dir")
            let fileLink = root.appendingPathComponent("file-link"), dirLink = root.appendingPathComponent("dir-link")
            let fm = FileManager.default
            try Data().write(to: file)
            try fm.createDirectory(at: directory, withIntermediateDirectories: false)
            try fm.createSymbolicLink(at: fileLink, withDestinationURL: file)
            try fm.createSymbolicLink(at: dirLink, withDestinationURL: directory)
            try fm.removeItem(at: file)
            try fm.removeItem(at: directory)
            let pkg = Package(name: "pkg", version: "1", providerID: "pip", installPath: dirLink.path)
            let report = BrokenPathChecker.check(results: [scan("pip", [pkg], environments: [environment(fileLink.path, root: dirLink.path)])])
            #expect(report.issues.map(\.issue) == [.brokenSymlink, .brokenSymlink, .brokenSymlink])
            #expect(report.issues.map(\.path) == [fileLink.path, dirLink.path, dirLink.path])
        }
    }

    @Test func executableMustBeARegularFileWithExecutePermission() throws {
        try withDirectory { root in
            let file = root.appendingPathComponent("not-executable")
            try Data().write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            let link = root.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            for path in [file.path, root.path, link.path, root.appendingPathComponent("missing").path] {
                let report = BrokenPathChecker.check(results: [scan("pip", environments: [environment(path)])])
                #expect(report.issues.map(\.issue) == [.missingExecutable])
                #expect(report.issues.first?.path == path)
            }
        }
    }

    @Test func liveAndDecodedV2SnapshotCheckTheSameDiskAndEncodeContext() throws {
        try withDirectory { root in
            let executable = root.appendingPathComponent("python")
            try Data().write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            let packageDir = root.appendingPathComponent("pkg").path, rootPath = root.appendingPathComponent("env").path
            let pkg = Package(name: "pkg", version: "3", providerID: "pip", installPath: packageDir, environmentId: "venv:1", instanceId: "pkg-3")
            let results = [scan("pip", [pkg], environments: [environment(executable.path, root: rootPath)])]
            let snapshot = SnapshotDocument(scope: ["pip"], providers: results.map(ProviderScanRecord.init))
            let decoded = try JSONDecoder().decode(SnapshotDocument.self, from: SweepPkgJSON.encode(snapshot))
            let offline = DoctorDocument(snapshot: decoded, snapshotFile: "scan.json")
            let live = DoctorDocument(results: results, generatedAt: "fixed", tool: ToolInfo(version: "test"))
            #expect(offline.summary == live.summary && offline.issues == live.issues)
            #expect(offline.source == "snapshot" && offline.snapshotFile == "scan.json")
            let encoded = try json(live)
            #expect(encoded["schemaVersion"] as? Int == 2 && encoded["kind"] as? String == "doctor")
            #expect(encoded["generatedAt"] as? String == "fixed")
            #expect(encoded["tool"] as? [String: String] == ["name": "sweep-pkg", "version": "test"])
            #expect(encoded["source"] as? String == "live" && encoded["snapshotFile"] == nil)
            #expect(encoded["summary"] as? [String: Int] == ["checkedPackages": 1, "checkedEnvironments": 1, "issueCount": 2])
            #expect(encoded["issues"] as? [[String: String]] == [
                ["issue": "missing_root_path", "provider": "pip", "environment": "venv:1", "path": rootPath],
                ["issue": "missing_install_path", "provider": "pip", "environment": "venv:1", "name": "pkg",
                 "version": "3", "instanceId": "pkg-3", "path": packageDir]
            ])
        }
    }

    @Test func v1SnapshotChecksSuccessfulProviderExecutableAndPackageInstallPaths() throws {
        try withDirectory { root in
            let path = root.appendingPathComponent("absent").path
            let statuses = ["ok", "failed", "notInstalled"]
            let providers = statuses.map { status -> [String: Any] in
                ["id": status, "displayName": status, "status": status, "complete": status == "ok",
                 "scanDurationMs": 0, "executablePath": path, "packages": status == "ok" ? [["name": "pkg", "version": "1", "installPath": path]] : []]
            }
            let input: [String: Any] = ["schemaVersion": 1, "kind": "snapshot", "generatedAt": "fixed",
                "tool": ["name": "sweep-pkg", "version": "1"], "scope": statuses,
                "host": ["os": "Linux", "osVersion": "6", "arch": "arm64"], "providers": providers]
            let snapshot = try JSONDecoder().decode(SnapshotDocument.self, from: JSONSerialization.data(withJSONObject: input))
            let report = BrokenPathChecker.check(snapshot: snapshot)
            #expect(report.summary.checkedEnvironments == 1 && report.summary.checkedPackages == 1)
            #expect(report.summary.issueCount == 2)
            #expect(report.issues.map(\.issue) == [.missingExecutable, .missingInstallPath])
            #expect(report.issues.allSatisfy { $0.environment == nil && $0.instanceId == nil })
        }
    }
}
