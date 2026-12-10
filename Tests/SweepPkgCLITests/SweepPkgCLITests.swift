import Foundation
@testable import SweepPkgCLI
import SweepPkgCore
import XCTest

final class SweepPkgCLITests: XCTestCase {
    private let ids = ["homebrew_formula", "homebrew_cask", "npm", "pip", "gem", "cargo", "uv_tool"]
    private let failed = "pip: scan failed: python3 exited with code 23: fixture error second line\n"

    private func fixture() throws -> CLIFixture {
        let fixture = try CLIFixture()
        let directory = fixture.directory
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return fixture
    }

    func testVersionAndHelpExitCleanly() throws {
        let cli = try fixture()
        let version = try cli.run(["--version"])
        XCTAssertEqual(version.status, 0)
        XCTAssertEqual(version.stdout, SweepPkgVersion.current + "\n")
        XCTAssertEqual(version.stderr, "")
        for command in [[], ["providers"], ["list"], ["search"], ["snapshot"], ["snapshot", "save"], ["snapshot", "diff"]] {
            let result = try cli.run(command + ["--help"])
            XCTAssertEqual(result.status, 0)
            XCTAssertTrue(result.stdout.contains("USAGE: sweep-pkg"))
            XCTAssertEqual(result.stderr, "")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testProvidersOnlyLocateTools() throws {
        let cli = try fixture()
        let result = try cli.run(["providers"])
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stderr, "")
        let tools = ["brew", "brew", "npm", "python3", "gem", "cargo", "uv"]
        let paths = tools.map { cli.directory.appendingPathComponent($0).path }
        let names = ["Homebrew Formulae", "Homebrew Casks", "npm Global", "pip (Python)", "Ruby Gems", "Cargo (Rust)", "uv Tools"]
        let lines = result.stdout.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "ID                NAME               AVAILABLE  EXECUTABLE")
        XCTAssertEqual(lines.count, ids.count + 2)
        for (i, line) in lines.dropFirst().dropLast().enumerated() {
            XCTAssertTrue(line.hasPrefix(ids[i] + "  "))
            XCTAssertTrue(line.contains(names[i]))
            XCTAssertTrue(line.hasSuffix("yes        " + paths[i]))
        }

        let json = try cli.run(["providers", "--json"]).jsonObject()
        XCTAssertEqual(json["schemaVersion"] as? Int, 2)
        XCTAssertEqual(json["kind"] as? String, "providers")
        XCTAssertEqual(json["tool"] as? [String: String], ["name": "sweep-pkg", "version": SweepPkgVersion.current])
        XCTAssertNotNil(json["generatedAt"])
        let providers = try XCTUnwrap(json["providers"] as? [[String: Any]])
        XCTAssertEqual(providers.compactMap { $0["id"] as? String }, ids)
        XCTAssertEqual(providers.compactMap { $0["executablePath"] as? String }, paths)
        XCTAssertEqual(providers.compactMap { $0["available"] as? Bool }, Array(repeating: true, count: ids.count))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testListOrdersVersionsAndSeparatesFailedScans() throws {
        let cli = try fixture()
        let result = try cli.run(["list"])
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stderr, failed)
        XCTAssertEqual(result.stdout, """
            PROVIDER          NAME        VERSION
            homebrew_formula  OpenSSL     10
            homebrew_formula  OpenSSL     2
            homebrew_formula  zeta        1
            npm               typescript  5

            """)
        let filtered = try cli.run(["list", "--provider", "npm"])
        XCTAssertEqual(filtered.status, 0)
        XCTAssertEqual(filtered.stderr, "")
        XCTAssertEqual(filtered.stdout, "PROVIDER  NAME        VERSION\nnpm       typescript  5\n")
    }

    func testListAndSearchJSONRetainFailedProviders() throws {
        let cli = try fixture()
        let selection = ["--provider", "pip", "--provider", "homebrew_formula", "--provider", "pip"]
        for command in [["list"], ["search", "eNs"]] {
            let json = try cli.run(command + selection + ["--json"]).jsonObject()
            XCTAssertEqual(json["kind"] as? String, command.first)
            XCTAssertEqual(json["query"] as? String, command.dropFirst().first)
            let records = try XCTUnwrap(json["providers"] as? [[String: Any]])
            XCTAssertEqual(records.compactMap { $0["id"] as? String }, ["homebrew_formula", "pip"])
            let packages = try XCTUnwrap(records.first?["packages"] as? [[String: String]])
            let expected = command == ["list"] ? ["OpenSSL 10", "OpenSSL 2", "zeta 1"] : ["OpenSSL 10", "OpenSSL 2"]
            XCTAssertEqual(packages.map { "\($0["name"] ?? "") \($0["version"] ?? "")" }, expected)
            XCTAssertEqual(records.last?["status"] as? String, "failed")
            XCTAssertEqual(records.last?["complete"] as? Bool, false)
            XCTAssertTrue((records.last?["error"] as? String)?.contains("fixture error") == true)
            XCTAssertEqual(records.last?["packages"] as? [[String: String]], [])
        }
        let calls = try String(contentsOf: cli.calls, encoding: .utf8).split(whereSeparator: \.isNewline)
        XCTAssertEqual(calls.filter { $0.hasPrefix("python3 ") }.count, 2)
        XCTAssertFalse(calls.contains { $0.contains("--cask") || $0.hasPrefix("npm ") || $0.hasPrefix("gem ") })
    }

    func testSearchTextAndMissingProviderFormatting() throws {
        let result = try fixture().run(["search", "eNs"])
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stderr, failed)
        XCTAssertEqual(result.stdout, """
            PROVIDER          NAME     VERSION
            homebrew_formula  OpenSSL  10
            homebrew_formula  OpenSSL  2

            """)
        let absent = ProviderScanRecord(.notInstalled(providerID: "gem", displayName: "Ruby Gems"))
        XCTAssertEqual(TextFormatter.diagnostic(absent), "gem: not installed")
        XCTAssertEqual(TextFormatter.packages([absent]), "PROVIDER  NAME  VERSION")
        let unavailable = ProviderAvailability(GemProvider(toolFinder: { _ in nil }))
        XCTAssertEqual(TextFormatter.providers([unavailable]), "ID   NAME       AVAILABLE  EXECUTABLE\ngem  Ruby Gems  no         -")
    }

    func testSaveAtomicallyReplacesFileAndCountsOnlySuccessfulProviders() throws {
        let cli = try fixture()
        let file = cli.directory.appendingPathComponent("before.json")
        let original = Data("previous contents".utf8)
        try original.write(to: file)
        let reader = try FileHandle(forReadingFrom: file)
        let result = try cli.run(["snapshot", "save", "before.json", "--provider", "pip", "--provider", "npm", "--provider", "npm"])
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "")
        XCTAssertEqual(result.stderr, "saved 1 package from 1 provider to before.json\n")
        XCTAssertEqual(try reader.readToEnd(), original)
        try reader.close()
        let snapshot = try SnapshotStore.load(from: file)
        XCTAssertEqual(snapshot.kind, "snapshot")
        XCTAssertEqual(snapshot.scope, ["npm", "pip"])
        XCTAssertEqual(snapshot.providers.map(\.status), [.ok, .failed])
        XCTAssertEqual(snapshot.providers.first?.packages.map(\.name), ["typescript"])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: cli.directory.path).contains { $0.hasSuffix(".tmp") })
    }

    func testDiffGroupsTextAndPreservesOriginalPathsInJSON() throws {
        let cli = try fixture()
        func npm(_ packages: [(String, String)]) -> ProviderScanRecord {
            let rows = packages.map {
                Package(name: $0.0, version: $0.1, providerID: "npm", environmentId: "default")
            }
            let environment = EnvironmentScanResult(
                id: "default", label: "default", kind: .default, executablePath: "/bin/npm", status: .ok, packages: rows
            )
            return .init(.init(providerID: "npm", displayName: "npm", status: .ok, packages: rows, environments: [environment]))
        }
        let gem = ProviderScanRecord(.notInstalled(providerID: "gem", displayName: "Ruby Gems"))
        let old = SnapshotDocument(scope: ["npm", "gem"], providers: [npm([("beta", "0"), ("alpha", "1")]), gem])
        let new = SnapshotDocument(scope: ["npm", "gem"], providers: [
            npm([("gamma", "4"), ("alpha", "2"), ("alpha", "1")]),
            .init(.failed(providerID: "gem", displayName: "Ruby Gems", error: "fixture failure")),
        ])
        try SnapshotStore.save(old, to: cli.directory.appendingPathComponent("old.json"))
        try SnapshotStore.save(new, to: cli.directory.appendingPathComponent("new.json"))
        let args = ["snapshot", "diff", "./old.json", "new.json"]
        let result = try cli.run(args)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stderr, "")
        XCTAssertEqual(result.stdout, """
            + npm  gamma  4
            - npm  beta   0
            ~ npm  alpha  1 -> 1, 2
            ? gem  availability_changed (both)

            """)
        let json = try cli.run(args + ["--json"]).jsonObject()
        XCTAssertEqual(json["kind"] as? String, "diff")
        XCTAssertEqual((json["before"] as? [String: String])?["file"], "./old.json")
        XCTAssertEqual((json["after"] as? [String: String])?["file"], "new.json")
        XCTAssertEqual(json["summary"] as? [String: Int], ["added": 1, "removed": 1, "changed": 1, "incomparable": 1])
        let changes = try XCTUnwrap(json["changes"] as? [[String: Any]])
        XCTAssertEqual(changes.compactMap { $0["kind"] as? String }, ["changed", "removed", "added"])
        XCTAssertEqual(changes.compactMap { $0["environment"] as? String }, ["default", "default", "default"])
        XCTAssertEqual(changes.first?["after"] as? [String], ["1", "2"])
        XCTAssertEqual((json["incomparable"] as? [[String: String]])?.first?["side"], "both")

        let unchanged = try cli.run(["snapshot", "diff", "old.json", "old.json"])
        XCTAssertEqual(unchanged.status, 0)
        XCTAssertEqual(unchanged.stdout, "no changes\n")
        XCTAssertEqual(unchanged.stderr, "")
    }

    func testSnapshotErrorsExitOne() throws {
        let cli = try fixture()
        let file = cli.directory.appendingPathComponent("input")
        try SnapshotStore.save(SnapshotDocument(scope: [], providers: []), to: cli.directory.appendingPathComponent("valid"))
        for (content, diagnostic) in [(nil, "Cannot read snapshot"), ("{broken", "Invalid snapshot JSON"),
                                      (#"{"schemaVersion":99}"#, "Unsupported snapshot schema version"),
                                      (#"{"schemaVersion":1,"kind":"list"}"#, "Expected document kind 'snapshot'")] {
            if let content { try Data(content.utf8).write(to: file) }
            let result = try cli.run(["snapshot", "diff", "valid", "input", "--json"])
            XCTAssertEqual(result.status, 1)
            XCTAssertEqual(result.stdout, "")
            XCTAssertTrue(result.stderr.contains(diagnostic), result.stderr)
        }
        let save = try cli.run(["snapshot", "save", "missing/out.json", "--provider", "gem"])
        XCTAssertEqual(save.status, 1)
        XCTAssertEqual(save.stdout, "")
        XCTAssertTrue(save.stderr.contains("Cannot write snapshot"))
    }

    func testMalformedUnknownSnapshotFieldsAreStillInvalidJSON() throws {
        let cli = try fixture()
        let file = cli.directory.appendingPathComponent("snapshot.json")
        let encoded = try SweepPkgJSON.encode(SnapshotDocument(scope: [], providers: []))
        let prefix = String(decoding: encoded, as: UTF8.self).dropLast() + ","
        // Future fields can contain numbers larger than Foundation's fixed numeric types.
        let valid = prefix + #""future":{"number":1e567,"string":",}]"}}"#
        for encoding in [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian] {
            try XCTUnwrap(valid.data(using: encoding)).write(to: file)
            let result = try cli.run(["snapshot", "diff", "snapshot.json", "snapshot.json"])
            XCTAssertEqual(result.status, 0, result.stderr)
        }
        for suffix in ["}", #""future": [1, ]}"#, #""future": {"name":"\q"}}"#, #""future": 01}"#] {
            try Data((prefix + suffix).utf8).write(to: file)
            let result = try cli.run(["snapshot", "diff", "snapshot.json", "snapshot.json"])
            XCTAssertEqual(result.status, 1, suffix)
            XCTAssertEqual(result.stdout, "")
            XCTAssertTrue(result.stderr.contains("Invalid snapshot JSON"))
        }
    }

    func testUsageErrorsExitTwoBeforeScanning() throws {
        let cli = try fixture()
        for args in [[], ["snapshot"], ["unknown"], ["providers", "--unknown"], ["list", "--provider"], ["search"], ["snapshot", "save"],
                     ["snapshot", "diff", "only-one"], ["snapshot", "save", "out", "--json"]] {
            let result = try cli.run(args)
            XCTAssertEqual(result.status, 2, args.description)
            XCTAssertEqual(result.stdout, "")
            XCTAssertTrue(result.stderr.contains("Usage:"))
        }
        for command in [["list"], ["search", "query"], ["snapshot", "save", "out"]] {
            let result = try cli.run(command + ["--provider", "npm", "--provider", "nonexistent"])
            XCTAssertEqual(result.status, 2)
            XCTAssertEqual(result.stdout, "")
            for id in ["nonexistent"] + ids { XCTAssertTrue(result.stderr.contains(id)) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("out").path))
    }
}
