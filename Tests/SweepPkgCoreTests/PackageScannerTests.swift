import Foundation
import SweepPkgCore
import Testing

private struct Provider: PackageProvider {
    let id: String
    var displayName: String { id }
    var iconName: String { "shippingbox" }
    var executablePath: String? { "/fixture/\(id)" }
    var onScan: @Sendable () async -> Void = {}

    func scan() async -> PackageScanResult {
        await onScan()
        return PackageScanResult(providerID: id, displayName: displayName, status: .ok)
    }
}

// Original four-requirement conformers still work through an existential.
private struct LegacyProvider: PackageProvider {
    let id = "legacy"
    let displayName = "Legacy"
    let iconName = "shippingbox"
    func scan() async -> PackageScanResult { .notInstalled(providerID: id, displayName: displayName) }
}

private actor ScanLog {
    var ids = [String]()
    func append(_ id: String) { ids.append(id) }
}

struct PackageScannerTests {
    @Test func defaultRegistrationOrder() async {
        let ids = await PackageScanner().availableProviderIDs()
        #expect(ids == ["homebrew_formula", "homebrew_cask", "npm", "pip", "gem", "cargo", "uv_tool"])
    }

    @Test func concurrentScansReturnInRegistrationOrder() async {
        let (stream, gate) = AsyncStream<Void>.makeStream()
        let log = ScanLog()
        let slow = Provider(id: "slow") {
            for await _ in stream {}
            await log.append("slow")
        }
        let fast = Provider(id: "fast") {
            await log.append("fast")
            gate.finish()
        }
        // Unblock a serial implementation so the ordering assertion can report the regression.
        let watchdog = Task {
            try await Task.sleep(for: .seconds(3))
            gate.finish()
        }
        defer { watchdog.cancel() }
        let scanner = PackageScanner(providers: [slow, fast])
        let results = await scanner.scanAll()
        #expect(await log.ids == ["fast", "slow"])
        #expect(results.map(\.providerID) == ["slow", "fast"])
    }

    @Test func metadataAndSelectedScans() async {
        let log = ScanLog()
        let scanner = PackageScanner(providers: [
            Provider(id: "a") { await log.append("a") }, LegacyProvider(),
            Provider(id: "b") { await log.append("b") },
        ])
        #expect(await scanner.availableProviderIDs() == ["a", "legacy", "b"])
        let snapshot = await scanner.providersSnapshot()
        #expect(snapshot.map(\.executablePath) == ["/fixture/a", nil, "/fixture/b"])
        #expect(await log.ids.isEmpty)
        #expect(await scanner.scan(providerID: "missing") == nil)
        #expect(await scanner.scan(providerID: "b")?.providerID == "b")
        #expect(await scanner.scan(providerIDs: []).isEmpty)
        let selected = await scanner.scan(providerIDs: ["b", "missing", "legacy", "b"])
        #expect(selected.map(\.providerID) == ["legacy", "b"])
        #expect(await log.ids == ["b", "b"])
    }

    @Test func modelDefaultsAndFailureMetadata() {
        let package = Package(name: "example", version: "1", providerID: "pip")
        #expect(package.id == "pip_example")
        let ok = PackageScanResult(providerID: "pip", displayName: "pip", status: .ok, packages: [package])
        #expect(ok.isComplete && ok.executablePath == nil)
        let absent = PackageScanResult.notInstalled(providerID: "pip", displayName: "pip")
        #expect(absent.status == .notInstalled && absent.isComplete && absent.executablePath == nil)
        let failed = PackageScanResult.failed(providerID: "pip", displayName: "pip", error: "error")
        #expect(failed.status == .failed("error") && !failed.isComplete && failed.scanDuration == 0)
        let timed = PackageScanResult.failed(
            providerID: "pip", displayName: "pip", error: "timeout", scanDuration: 2, executablePath: "/venv/bin/python3"
        )
        #expect(!timed.isComplete && timed.scanDuration == 2 && timed.executablePath == "/venv/bin/python3")
    }
}
