import Foundation
import SweepPkgCore
import Testing

struct SnapshotDifferTests {
    private func scan(
        _ id: String = "pip", _ packages: [(String, String)] = [],
        status: PackageScanResult.Status = .ok, complete: Bool = true, warning: String? = nil,
        executable: String? = "/bin/tool", installPath: String? = nil, duration: TimeInterval = 0
    ) -> ProviderScanRecord {
        ProviderScanRecord(PackageScanResult(
            providerID: id, displayName: id, status: status,
            packages: packages.map { Package(name: $0.0, version: $0.1, providerID: id, installPath: installPath) },
            scanDuration: duration, warning: warning, isComplete: complete, executablePath: executable
        ))
    }

    private func diff(
        _ before: [ProviderScanRecord], _ after: [ProviderScanRecord],
        beforeScope: [String]? = nil, afterScope: [String]? = nil
    ) -> DiffDocument {
        SnapshotDiffer.compare(
            before: SnapshotDocument(generatedAt: "2026-12-10T08:00:00Z", scope: beforeScope ?? before.map(\.id), providers: before),
            after: SnapshotDocument(generatedAt: "2026-12-10T08:04:00Z", scope: afterScope ?? after.map(\.id), providers: after),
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
        #expect(issue.provider == "pip" && issue.reason == reason && issue.side == side, sourceLocation: sourceLocation)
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
        let unchanged = diff([absent], [absent])
        #expect(unchanged.changes.isEmpty && unchanged.incomparable.isEmpty)
    }

    @Test func addingAndCleaningUpAnInstalledVersion() throws {
        let brew = "homebrew_formula"
        let old = scan(brew, [("openssl@3", "3.3.2")])
        let both = scan(brew, [("openssl@3", "3.4.0"), ("openssl@3", "3.3.2"), ("openssl@3", "3.4.0")])
        let latest = scan(brew, [("openssl@3", "3.4.0")])
        let addedVersion = diff([old], [both])
        let cleaned = diff([both], [latest])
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

    @Test func metadataOnlyAndRepeatedVersionsProduceNoChanges() {
        let left = scan("pip", [("demo", "2"), ("demo", "10")], installPath: "/old", duration: 0.2)
        let right = scan("pip", [("demo", "10"), ("demo", "2"), ("demo", "2")], installPath: "/new", duration: 1.0)
        let result = diff([left], [right])
        #expect(result.changes.isEmpty && result.incomparable.isEmpty)
    }

    @Test func stableScopeOrderCaseSensitiveNamesVersionOrderAndSummary() throws {
        let before = [scan("pip", [("Zed", "1"), ("Foo", "1")]), scan("npm")]
        let after = [scan("npm", [("typescript", "5.7.2")]), scan("pip", [("foo", "1"), ("Zed", "2"), ("Zed", "10")])]
        let result = diff(before, after, beforeScope: ["gem", "pip", "npm", "pip"], afterScope: ["npm", "pip", "go", "apt", "go"])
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
        #expect(json["kind"] as? String == "diff" && json["schemaVersion"] as? Int == 1)
        #expect(json["before"] as? [String: String] == ["file": "./before.json", "generatedAt": "2026-12-10T08:00:00Z"])
        #expect(json["after"] as? [String: String] == ["file": "../after.json", "generatedAt": "2026-12-10T08:04:00Z"])
        let problems = try #require(json["incomparable"] as? [[String: String]])
        #expect(problems.first == ["provider": "gem", "reason": "not_in_scope", "side": "after"])
    }
}
