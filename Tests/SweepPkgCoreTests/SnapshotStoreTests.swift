import Foundation
import SweepPkgCore
import Testing

struct SnapshotStoreTests {
    private func withFile(_ test: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try test(directory.appendingPathComponent("snapshot.json"))
        } catch {
            try FileManager.default.removeItem(at: directory)
            throw error
        }
        try FileManager.default.removeItem(at: directory)
    }

    private func snapshot() -> SnapshotDocument {
        let package = Package(
            name: "typescript", version: "5.7.2", providerID: "npm", environmentId: "nvm:A",
            fingerprint: "0123456789abcdef", instanceId: "npm::::typescript::5.7.2#0123456789abcdef"
        )
        let environment = EnvironmentScanResult(
            id: "nvm:A", label: "Node A", kind: .nvm, executablePath: "/node/bin/npm", rootPath: "/node",
            status: .ok, packages: [package], scanDuration: 0.125, warning: "sample warning"
        )
        let result = PackageScanResult(
            providerID: "npm", displayName: "npm Global", status: .ok,
            packages: [package], scanDuration: 0.4127, environments: [environment]
        )
        return SnapshotDocument(generatedAt: "2026-12-10T08:00:00Z", scope: ["npm"], providers: [.init(result)])
    }

    @Test func roundTripReplacesFileWithoutChangingAnOpenReader() throws {
        try withFile { url in
            let original = snapshot()
            let replacement = SnapshotDocument(scope: [], providers: [])
            try SnapshotStore.save(original, to: url)
            #expect(try SnapshotStore.load(from: url) == original)
            let reader = try FileHandle(forReadingFrom: url)
            try SnapshotStore.save(replacement, to: url)
            #expect(try SnapshotStore.load(from: url) == replacement)
            let oldBytes = try reader.readToEnd()
            try reader.close()
            let originalBytes = try SweepPkgJSON.encode(original)
            #expect(oldBytes == originalBytes)
            #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["snapshot.json"])
        }
    }

    @Test func dependencyMetadataRoundTripsKnownEmptyAndMissingValuesPerInstance() throws {
        let packages = (1...3).map { Package(name: "demo", version: String($0), providerID: "pip") }
        let metadata = DependencyCollectionResult(byInstanceId: [
            packages[0].analysisKey: .init(directDependencies: ["z", "a"]),
            packages[1].analysisKey: .init(directDependencies: [])
        ])
        let scan = PackageScanResult(providerID: "pip", displayName: "Python", status: .ok, packages: packages)
        let snapshot = SnapshotDocument(scope: ["pip"], providers: [.init(scan, dependencies: metadata)])
        try withFile { url in
            try SnapshotStore.save(snapshot, to: url)
            let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let provider = try #require((json["providers"] as? [[String: Any]])?.first)
            let rows = try #require(provider["packages"] as? [[String: Any]])
            #expect(rows.count == 3)
            #expect(rows[0]["dependencies"] as? [String] == ["a", "z"])
            #expect(rows[1]["dependencies"] as? [String] == [])
            #expect(rows[2]["dependencies"] == nil)
            #expect(try SnapshotStore.load(from: url) == snapshot)
        }
    }

    @Test func failedRenamePreservesDestinationAndCleansTempFile() throws {
        try withFile { url in
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            let marker = url.appendingPathComponent("existing.txt")
            try Data("original".utf8).write(to: marker)
            #expect(throws: SnapshotError.self) { try SnapshotStore.save(snapshot(), to: url) }
            #expect(try Data(contentsOf: marker) == Data("original".utf8))
            #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["snapshot.json"])
        }
    }

    @Test func schemaKeysOptionalFieldsAndForwardCompatibleRead() throws {
        let document = snapshot()
        let data = try SweepPkgJSON.encode(document)
        #expect(try SweepPkgJSON.encode(document) == data)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["schemaVersion", "kind", "generatedAt", "tool", "scope", "host", "providers"])
        #expect(json["schemaVersion"] as? Int == 2)
        #expect(json["kind"] as? String == "snapshot")
        #expect(json["tool"] as? [String: String] == ["name": "sweep-pkg", "version": SweepPkgVersion.current])
        var provider = try #require((json["providers"] as? [[String: Any]])?.first)
        #expect(Set(provider.keys) == ["id", "displayName", "status", "complete", "scanDurationMs", "environments", "packages"])
        #expect(provider["scanDurationMs"] as? Int == 413)
        #expect(provider["packages"] as? [[String: String]] == [[
            "name": "typescript", "version": "5.7.2", "environmentId": "nvm:A",
            "fingerprint": "0123456789abcdef", "instanceId": "npm::::typescript::5.7.2#0123456789abcdef",
        ]])
        let env = try #require((provider["environments"] as? [[String: Any]])?.first)
        #expect(Set(env.keys) == ["id", "label", "kind", "executablePath", "rootPath", "status", "complete", "warning", "scanDurationMs"])
        #expect(env["id"] as? String == "nvm:A" && env["label"] as? String == "Node A" && env["kind"] as? String == "nvm")
        #expect(env["executablePath"] as? String == "/node/bin/npm" && env["rootPath"] as? String == "/node")
        #expect(env["status"] as? String == "ok" && env["complete"] as? Bool == true)
        #expect(env["scanDurationMs"] as? Int == 125 && env["warning"] as? String == "sample warning")
        json["futureField"] = true
        provider["futureProviderField"] = ["enabled": false]
        json["providers"] = [provider]
        try withFile { url in
            try JSONSerialization.data(withJSONObject: json).write(to: url)
            #expect(try SnapshotStore.load(from: url) == document)
        }
    }

    @Test func loadsAndResavesV1WithoutInventingEnvironmentMetadata() throws {
        let legacy = """
        {"schemaVersion":1,"kind":"snapshot","generatedAt":"2026-12-10T08:00:00Z",
         "tool":{"name":"sweep-pkg","version":"0.1.0"},"host":{"os":"Linux","osVersion":"1","arch":"arm64"},
         "scope":["pip"],"providers":[{"id":"pip","displayName":"Python","status":"ok","complete":true,
         "scanDurationMs":25,"executablePath":"/bin/python","packages":[{"name":"demo","version":"1"}]}]}
        """
        try withFile { url in
            try Data(legacy.utf8).write(to: url)
            let snapshot = try SnapshotStore.load(from: url)
            let provider = try #require(snapshot.providers.first)
            #expect(snapshot.schemaVersion == 1 && provider.environments == nil)
            #expect(provider.packages == [PackageRecord(name: "demo", version: "1")])
            try SnapshotStore.save(snapshot, to: url)
            let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? NSDictionary
            let original = try JSONSerialization.jsonObject(with: Data(legacy.utf8)) as? NSDictionary
            #expect(saved == original)
        }
    }

    @Test func rejectsInvalidHeadersBeforeDecodingPayload() throws {
        try withFile { url in
            for version in [0, 3, 99] {
                try Data("{\"schemaVersion\":\(version)}".utf8).write(to: url)
                #expect(throws: SnapshotError.unsupportedSchemaVersion(found: version, supported: 2)) {
                    try SnapshotStore.load(from: url)
                }
            }
            try Data(#"{"schemaVersion":1,"kind":"list"}"#.utf8).write(to: url)
            #expect(throws: SnapshotError.unexpectedKind(found: "list")) { try SnapshotStore.load(from: url) }
        }
    }

    @Test func reportsFileAndDecodingErrors() throws {
        try withFile { url in
            do {
                _ = try SnapshotStore.load(from: url)
                Issue.record("Expected an unreadable-file error")
            } catch SnapshotError.cannotRead(let file, let detail) {
                #expect(file == url.path && !detail.isEmpty)
            }
            try Data("{broken".utf8).write(to: url)
            do {
                _ = try SnapshotStore.load(from: url)
                Issue.record("Expected an invalid-JSON error")
            } catch SnapshotError.invalidDocument(let file, let detail) {
                #expect(file == url.path && !detail.isEmpty)
            }
        }
    }

    @Test func hostAndTimestampContainOnlySpecifiedMetadata() throws {
        let host = HostInfo.current()
        let json = try #require(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(host)) as? [String: String])
        #expect(Set(json.keys) == ["os", "osVersion", "arch"])
        #if os(macOS)
        #expect(host.os == "macOS")
        #elseif os(Linux)
        #expect(host.os == "Linux")
        #endif
        #if arch(arm64)
        #expect(host.arch == "arm64")
        #elseif arch(x86_64)
        #expect(host.arch == "x86_64")
        #endif
        #expect(!host.arch.isEmpty)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #expect(host.osVersion == "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
        #expect(SweepPkgJSON.timestamp(Date(timeIntervalSince1970: 0)) == "1970-01-01T00:00:00Z")
    }

    @Test func scanConversionPreservesWarningsAndSortsByNameThenVersion() {
        let names = [("z", "0"), ("alpha", "2"), ("Alpha", "2"), ("alpha", "10")]
        let packages = names.map { Package(name: $0.0, version: $0.1, providerID: "pip", installPath: "/fixture") }
        let record = ProviderScanRecord(PackageScanResult(
            providerID: "pip", displayName: "Python", status: .ok, packages: packages, scanDuration: -1,
            warning: "partial output", isComplete: false, executablePath: "/bin/python3"
        ))
        #expect(record.scanDurationMs == 0 && !record.complete)
        #expect(record.warning == "partial output" && record.executablePath == "/bin/python3")
        #expect(record.packages.map { "\($0.name) \($0.version)" } == ["alpha 10", "Alpha 2", "alpha 2", "z 0"])
        #expect(record.packages.allSatisfy { $0.installPath == "/fixture" })
        let failed = ProviderScanRecord(.failed(providerID: "pip", displayName: "Python", error: "timeout"))
        #expect(failed.status == .failed && !failed.complete && failed.error == "timeout" && failed.packages.isEmpty)
        let absent = ProviderScanRecord(.notInstalled(providerID: "pip", displayName: "Python"))
        #expect(absent.status == .notInstalled && absent.complete && absent.packages.isEmpty && absent.environments == [])
    }

    @Test func equalNamesAndVersionsSortByEnvironmentThenInstallPathThenInstanceId() {
        let rows = [("B", "/a", "1"), ("A", "/z", "2"), ("A", "/a", "4"), ("A", "/a", "3")]
        let packages = rows.map {
            Package(name: "demo", version: "1", providerID: "pip", installPath: $0.1, environmentId: $0.0, instanceId: $0.2)
        }
        let record = ProviderScanRecord(.init(providerID: "pip", displayName: "Python", status: .ok, packages: packages))
        #expect(record.packages.map(\.instanceId) == ["3", "4", "2", "1"])
    }

    @Test func cliDocumentsShareMetadataAndSearchRetainsProviderStatus() throws {
        let ok = ProviderScanRecord(PackageScanResult(
            providerID: "npm", displayName: "npm", status: .ok,
            packages: ["typescript", "esbuild"].map { Package(name: $0, version: "1", providerID: "npm") }
        ))
        let absent = ProviderScanRecord(.notInstalled(providerID: "gem", displayName: "Ruby Gems"))
        let failed = ProviderScanRecord(.failed(providerID: "pip", displayName: "Python", error: "timeout"))
        let list = ListDocument(providers: [ok, absent, failed])
        let search = SearchDocument(query: "ScRiPt", providers: list.providers)
        #expect(search.providers.map(\.packages) == [[PackageRecord(name: "typescript", version: "1")], [], []])
        #expect(search.providers.map(\.status) == [.ok, .notInstalled, .failed])
        #expect(list.providers[0].packages.count == 2)
        let listJSON = try #require(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(list)) as? [String: Any])
        let searchJSON = try #require(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(search)) as? [String: Any])
        let fields: Set<String> = ["schemaVersion", "kind", "generatedAt", "tool", "providers"]
        #expect(Set(listJSON.keys) == fields && listJSON["kind"] as? String == "list")
        #expect(Set(searchJSON.keys) == fields.union(["query"]) && searchJSON["kind"] as? String == "search")
        #expect(searchJSON["query"] as? String == "ScRiPt")

        struct FixtureProvider: PackageProvider {
            let id = "gem"
            let displayName = "Ruby Gems"
            let iconName = "gem"
            let executablePath: String?
            func scan() async -> PackageScanResult { .notInstalled(providerID: id, displayName: displayName) }
        }
        let availability = ProvidersDocument(providers: [nil, "/usr/bin/gem"].map {
            ProviderAvailability(FixtureProvider(executablePath: $0))
        })
        let json = try #require(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(availability)) as? [String: Any])
        #expect(Set(json.keys) == fields && json["kind"] as? String == "providers")
        let rows = try #require(json["providers"] as? [[String: Any]])
        #expect(Set(rows[0].keys) == ["id", "displayName", "available"] && rows[0]["available"] as? Bool == false)
        #expect(rows[1]["available"] as? Bool == true && rows[1]["executablePath"] as? String == "/usr/bin/gem")
    }
}
