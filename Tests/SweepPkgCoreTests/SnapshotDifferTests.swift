import Foundation
import SweepPkgCore
import Testing

struct SnapshotDifferTests {
    private func scan(
        _ id: String = "pip", _ packages: [(String, String)] = [],
        status: PackageScanResult.Status = .ok, complete: Bool = true, warning: String? = nil,
        executable: String? = "/bin/tool", installPath: String? = nil, duration: TimeInterval = 0
    ) -> [String: Any] {
        var record: [String: Any] = [
            "id": id, "displayName": id, "complete": complete, "scanDurationMs": Int(duration * 1000),
            "packages": packages.map { name, version in
                var package = ["name": name, "version": version]
                package["installPath"] = installPath
                return package
            },
        ]
        switch status {
        case .ok: record["status"] = "ok"
        case .notInstalled: record["status"] = "notInstalled"
        case .failed(let message):
            record["status"] = "failed"
            record["error"] = message
            record["complete"] = false
        }
        record["executablePath"] = executable
        record["warning"] = warning
        return record
    }

    private func v1(_ providers: [[String: Any]], scope: [String]? = nil, at time: String = "before") throws -> SnapshotDocument {
        let json: [String: Any] = [
            "schemaVersion": 1, "kind": "snapshot", "generatedAt": time,
            "tool": ["name": "sweep-pkg", "version": "0.1.0"],
            "host": ["os": "Linux", "osVersion": "1", "arch": "arm64"],
            "scope": scope ?? providers.compactMap { $0["id"] as? String }, "providers": providers,
        ]
        return try JSONDecoder().decode(SnapshotDocument.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func diff(
        _ before: [[String: Any]], _ after: [[String: Any]],
        beforeScope: [String]? = nil, afterScope: [String]? = nil
    ) throws -> DiffDocument {
        try diff(v1(before, scope: beforeScope, at: "2026-12-10T08:00:00Z"),
                 v1(after, scope: afterScope, at: "2026-12-10T08:04:00Z"))
    }

    private func diff(_ before: SnapshotDocument, _ after: SnapshotDocument) -> DiffDocument {
        SnapshotDiffer.compare(
            before: before, after: after,
            beforeFile: "./before.json", afterFile: "../after.json", generatedAt: "2026-12-10T08:05:00Z"
        )
    }

    private func checkProblem(
        _ result: DiffDocument, _ reason: IncomparableProvider.Reason, _ side: IncomparableProvider.Side,
        details: [String] = [], sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        #expect(result.changes.isEmpty, sourceLocation: sourceLocation)
        #expect(result.summary.added == 0 && result.summary.removed == 0 && result.summary.changed == 0, sourceLocation: sourceLocation)
        #expect(result.summary.incomparable == 1 && result.incomparable.count == 1, sourceLocation: sourceLocation)
        let issue = try #require(result.incomparable.first, sourceLocation: sourceLocation)
        #expect(issue.environment == nil && issue.provider == "pip" && issue.reason == reason && issue.side == side, sourceLocation: sourceLocation)
        for text in details {
            #expect(issue.detail?.contains(text) == true, sourceLocation: sourceLocation)
        }
    }

    @Test func scopeTakesPriorityOverFailureEvenWhenAnOutOfScopeRecordExists() throws {
        let failed = scan(status: .failed("timeout"))
        try checkProblem(diff([failed], [failed], beforeScope: []), .notInScope, .before)
        try checkProblem(diff([failed], [failed], afterScope: []), .notInScope, .after)
    }

    @Test func failedOrMissingRecordOnEitherSideBlocksPackageComparison() throws {
        let ok = scan("pip", (0..<120).map { ("pkg-\($0)", "1") }, executable: "/old/python3")
        let failed = scan(status: .failed("timed out"), executable: "/new/python3")
        try checkProblem(diff([ok], [failed]), .scanFailed, .after, details: ["timed out"])
        try checkProblem(diff([failed], [ok]), .scanFailed, .before, details: ["timed out"])
        try checkProblem(diff([failed], [scan(status: .failed("bad data"))]), .scanFailed, .both, details: ["timed out", "bad data"])
        try checkProblem(diff([], [ok], beforeScope: ["pip"]), .scanFailed, .before, details: ["Missing"])
        try checkProblem(diff([ok], [], afterScope: ["pip"]), .scanFailed, .after, details: ["Missing"])
        try checkProblem(diff([], [failed], beforeScope: ["pip"]), .scanFailed, .both, details: ["Missing", "timed out"])
    }

    @Test func incompletePrecedesAvailabilityAndPathChanges() throws {
        let partial = scan("pip", [("partial", "1")], complete: false, warning: "truncated")
        let absent = scan(status: .notInstalled, executable: nil)
        let ok = scan(executable: "/elsewhere")
        try checkProblem(diff([partial], [absent]), .incomplete, .before, details: ["truncated"])
        try checkProblem(diff([ok], [partial]), .incomplete, .after, details: ["truncated"])
        try checkProblem(diff([partial], [scan(complete: false)]), .incomplete, .both, details: ["truncated", "Incomplete"])
        try checkProblem(diff([partial], [scan(status: .failed("failed"))]), .scanFailed, .after, details: ["failed"])
    }

    @Test func availabilityAndExecutableChanges() throws {
        let absent = scan(status: .notInstalled, executable: nil)
        let old = scan("pip", [("requests", "1")], executable: "/opt/homebrew/bin/python3")
        let new = scan(executable: "~/proj/.venv/bin/python3")
        try checkProblem(diff([old], [absent]), .availabilityChanged, .both)
        try checkProblem(diff([absent], [new]), .availabilityChanged, .both)
        try checkProblem(diff([old], [new]), .executableChanged, .both, details: ["/opt/homebrew/bin/python3", "~/proj/.venv/bin/python3"])
        try checkProblem(diff([scan(executable: nil)], [new]), .executableChanged, .both)
        let unchanged = try diff([absent], [absent])
        #expect(unchanged.changes.isEmpty && unchanged.incomparable.isEmpty)
    }

    @Test func addingAndCleaningUpAnInstalledVersion() throws {
        let brew = "homebrew_formula"
        let old = scan(brew, [("openssl@3", "3.3.2")])
        let both = scan(brew, [("openssl@3", "3.4.0"), ("openssl@3", "3.3.2"), ("openssl@3", "3.4.0")])
        let latest = scan(brew, [("openssl@3", "3.4.0")])
        let addedVersion = try diff([old], [both])
        let cleaned = try diff([both], [latest])
        for result in [addedVersion, cleaned] {
            #expect(result.summary.changed == 1 && result.changes.count == 1)
            let change = try #require(result.changes.first)
            #expect(change.provider == brew && change.name == "openssl@3" && change.kind == .changed)
        }
        #expect(addedVersion.changes.first?.before == ["3.3.2"])
        #expect(addedVersion.changes.first?.after == ["3.3.2", "3.4.0"])
        #expect(cleaned.changes.first?.before == ["3.3.2", "3.4.0"])
        #expect(cleaned.changes.first?.after == ["3.4.0"])
    }

    @Test func metadataOnlyAndRepeatedVersionsProduceNoChanges() throws {
        let left = scan("pip", [("demo", "2"), ("demo", "10")], installPath: "/old", duration: 0.2)
        let right = scan("pip", [("demo", "10"), ("demo", "2"), ("demo", "2")], installPath: "/new", duration: 1.0)
        let result = try diff([left], [right])
        #expect(result.changes.isEmpty && result.incomparable.isEmpty)
    }

    @Test func stableScopeOrderCaseSensitiveNamesVersionOrderAndSummary() throws {
        let before = [scan("pip", [("Zed", "1"), ("Foo", "1")]), scan("npm")]
        let after = [scan("npm", [("typescript", "5.7.2")]), scan("pip", [("foo", "1"), ("Zed", "2"), ("Zed", "10")])]
        let result = try diff(before, after, beforeScope: ["gem", "pip", "npm", "pip"], afterScope: ["npm", "pip", "go", "apt", "go"])
        #expect(result.changes.map(\.provider) == ["pip", "pip", "pip", "npm"])
        #expect(result.changes.map(\.name) == ["Foo", "foo", "Zed", "typescript"])
        #expect(result.changes.map(\.kind) == [.removed, .added, .changed, .added])
        #expect(result.changes.map(\.before) == [["1"], [], ["1"], []])
        #expect(result.changes.map(\.after) == [[], ["1"], ["10", "2"], ["5.7.2"]])
        #expect(result.incomparable.map(\.provider) == ["gem", "go", "apt"])
        #expect(result.incomparable.map(\.side) == [.after, .before, .before])
        #expect(result.summary.added == 2 && result.summary.removed == 1 && result.summary.changed == 1 && result.summary.incomparable == 3)
        let json = try #require(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(result)) as? [String: Any])
        #expect(Set(json.keys) == ["kind", "schemaVersion", "generatedAt", "tool", "before", "after", "changes", "summary", "incomparable"])
        #expect(json["kind"] as? String == "diff" && json["schemaVersion"] as? Int == 2)
        #expect(json["before"] as? [String: String] == ["file": "./before.json", "generatedAt": "2026-12-10T08:00:00Z"])
        #expect(json["after"] as? [String: String] == ["file": "../after.json", "generatedAt": "2026-12-10T08:04:00Z"])
        let changes = try #require(json["changes"] as? [[String: Any]])
        #expect(changes.allSatisfy { $0["environment"] == nil })
        let problems = try #require(json["incomparable"] as? [[String: String]])
        #expect(problems.first == ["provider": "gem", "reason": "not_in_scope", "side": "after"])
    }

    private func env(
        _ id: String, _ versions: [String] = [], path: String? = nil,
        status: PackageScanResult.Status = .ok, complete: Bool = true
    ) -> EnvironmentScanResult {
        EnvironmentScanResult(
            id: id, label: id, kind: .venv, executablePath: path ?? "/\(id)/python",
            status: status, packages: versions.map { Package(name: "demo", version: $0, providerID: "pip", environmentId: id) },
            isComplete: complete
        )
    }

    private func v2(_ environments: [EnvironmentScanResult], dependencies: [String: [String]] = [:]) -> SnapshotDocument {
        let successful = environments.filter { $0.status == .ok }
        let provider = ProviderScanRecord(PackageScanResult(
            providerID: "pip", displayName: "pip", status: successful.isEmpty ? .failed("all failed") : .ok,
            packages: successful.flatMap(\.packages), isComplete: environments.allSatisfy { $0.status == .ok && $0.isComplete },
            executablePath: environments.first?.executablePath, environments: environments
        ), dependencies: .init(byInstanceId: dependencies.mapValues { .init(directDependencies: $0) }))
        return SnapshotDocument(scope: ["pip"], providers: [provider])
    }

    @Test func dependencyChangesUseCollectedVersionUnionWithinEachComparableEnvironment() throws {
        let b = env("B", ["1", "2", "3"])
        let a = env("A", ["1"])
        let newA = env("A", ["2"])
        let excluded = env("X", ["1"])
        let before = v2([b, a, excluded], dependencies: [
            b.packages[0].analysisKey: ["kept", "z", "a"], b.packages[1].analysisKey: ["z", "second"],
            a.packages[0].analysisKey: [], excluded.packages[0].analysisKey: ["old"]
        ])
        let after = v2([newA, b, env("X", ["1"], complete: false)], dependencies: [
            b.packages[1].analysisKey: ["added", "kept"], b.packages[2].analysisKey: ["second", "another"],
            newA.packages[0].analysisKey: ["z"], excluded.packages[0].analysisKey: []
        ])
        let result = diff(before, after)
        let changes = try #require(result.dependencyChanges)
        #expect(changes.map(\.provider) == ["pip", "pip"] && changes.map(\.name) == ["demo", "demo"])
        #expect(changes.map(\.environment) == ["B", "A"])
        #expect(changes.map(\.added) == [["added", "another"], ["z"]])
        #expect(changes.map(\.removed) == [["a", "z"], []])
        #expect(result.changes.map(\.environment) == ["A"] && result.summary.changed == 1)
        #expect(result.incomparable.map(\.environment) == ["X"])
    }

    @Test func equalAndUncollectedDependenciesAreOmittedInBothDirections() throws {
        let environment = env("A", ["1"])
        let collected = v2([environment], dependencies: [environment.packages[0].analysisKey: ["helper"]])
        let legacy = try v1([scan("pip", [("demo", "1")], executable: "/A/python")])
        for other in [collected, v2([environment]), legacy] {
            for result in [diff(collected, other), diff(other, collected)] {
                #expect(result.incomparable.isEmpty && result.dependencyChanges == nil)
                let json = try #require(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(result)) as? [String: Any])
                #expect(json["dependencyChanges"] == nil)
            }
        }
    }

    @Test func v2IsolatesVersionSetsAndFailuresByEnvironment() {
        let before = v2([env("venv:A", ["1"]), env("venv:B", ["2"])])
        for second in [env("venv:B", ["2"]), env("venv:B", status: .failed("timeout")), env("venv:B", complete: false)] {
            let result = diff(before, v2([second, env("venv:A", ["2"])]))
            #expect(result.changes.map(\.environment) == ["venv:A"])
            #expect(result.changes.map(\.kind) == [.changed])
            #expect(result.changes.first?.before == ["1"] && result.changes.first?.after == ["2"])
            if second.status == .ok && second.isComplete {
                #expect(result.incomparable.isEmpty)
            } else {
                #expect(result.incomparable.map(\.environment) == ["venv:B"])
                #expect(result.incomparable.map(\.reason) == [second.status == .ok ? .incomplete : .scanFailed])
                #expect(result.incomparable.map(\.side) == [.after])
            }
        }
    }

    @Test func v2ReportsScopeAndPathChangesInEnvironmentOrder() {
        let before = v2([env("B", ["1"]), env("A", ["1"])])
        let after = v2([env("A", ["2"], path: "/new/python"), env("C", ["3"])])
        let result = diff(before, after)
        #expect(result.changes.isEmpty)
        #expect(result.incomparable.map(\.environment) == ["B", "A", "C"])
        #expect(result.incomparable.map(\.reason) == [.notInScope, .executableChanged, .notInScope])
        #expect(result.incomparable.map(\.side) == [.after, .both, .before])
        #expect(result.incomparable[1].detail == "before: /A/python, after: /new/python")
    }

    @Test func v2HandlesEmptyEnvironmentDiagnosticsAfterAvailability() throws {
        let ok = v2([env("A")])
        let failed = v2([])
        let partial = SnapshotDocument(scope: ["pip"], providers: [.init(.init(
            providerID: "pip", displayName: "pip", status: .ok, warning: "truncated", isComplete: false
        ))])
        let absent = SnapshotDocument(scope: ["pip"], providers: [.init(.notInstalled(providerID: "pip", displayName: "pip"))])
        try checkProblem(diff(failed, ok), .scanFailed, .before, details: ["all failed"])
        try checkProblem(diff(ok, partial), .incomplete, .after, details: ["truncated"])
        try checkProblem(diff(absent, failed), .availabilityChanged, .both)
        #expect(diff(absent, absent).incomparable.isEmpty)
    }

    @Test func mixedVersionsCompareOnlyTheUniqueMatchingExecutableInBothDirections() throws {
        let legacy = try v1([scan("pip", [("demo", "1")], executable: "/B/python")])
        let modern = v2([env("A", ["9"]), env("B", ["2"])])
        for legacyFirst in [true, false] {
            let result = legacyFirst ? diff(legacy, modern) : diff(modern, legacy)
            #expect(result.changes.map(\.environment) == ["B"])
            #expect(result.changes.map(\.kind) == [.changed])
            #expect(result.changes.first?.before == [legacyFirst ? "1" : "2"])
            #expect(result.changes.first?.after == [legacyFirst ? "2" : "1"])
            #expect(result.incomparable.map(\.environment) == ["A"])
            #expect(result.incomparable.map(\.reason) == [.notInScope])
            #expect(result.incomparable.first?.detail == "Environment not recorded in schemaVersion 1 snapshot")
            #expect(result.incomparable.map(\.side) == [legacyFirst ? .before : .after])
        }
    }

    @Test func mixedVersionsRequireAUniqueKnownPath() throws {
        let modern = v2([env("A", path: "/shared"), env("B", path: "/shared")])
        for path: String? in ["/shared", "/missing", nil] {
            let legacy = try v1([scan(executable: path)])
            for result in [diff(legacy, modern), diff(modern, legacy)] {
                try checkProblem(result, .executableChanged, .both, details: [path ?? "(unknown)", "/shared"])
            }
        }
    }

    @Test func mixedVersionsCheckLegacyScanBeforeAlignmentAndMatchedScanBeforePackages() throws {
        for (record, reason) in [(scan(status: .failed("timeout")), IncomparableProvider.Reason.scanFailed),
                                 (scan(complete: false), .incomplete)] {
            let legacy = try v1([record])
            let modern = v2([env("A"), env("B")])
            try checkProblem(diff(legacy, modern), reason, .before)
            try checkProblem(diff(modern, legacy), reason, .after)
        }
        let legacy = try v1([scan(executable: "/A/python")])
        for (matched, reason) in [(env("A", status: .failed("timeout")), IncomparableProvider.Reason.scanFailed),
                                  (env("A", complete: false), .incomplete)] {
            let modern = v2([matched, env("B")])
            for legacyFirst in [true, false] {
                let result = legacyFirst ? diff(legacy, modern) : diff(modern, legacy)
                #expect(result.changes.isEmpty)
                #expect(result.incomparable.map(\.reason) == [reason, .notInScope])
                #expect(result.incomparable.map(\.environment) == ["A", "B"])
                #expect(result.incomparable.map(\.side) == (legacyFirst ? [.after, .before] : [.before, .after]))
            }
        }
    }
}
