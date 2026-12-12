import ArgumentParser
import Foundation
import SweepPkgCore

struct ManifestCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "manifest", abstract: "Export, check and sync a portable package manifest.",
                                                    subcommands: [Export.self, Check.self, Sync.self])

    struct Inputs: ParsableArguments {
        @Argument(help: "Manifest JSON file.", completion: .file()) var file: String
        @Option(help: "Select a provider ID. Repeat to select several.") var provider: [String] = []
        @Flag(help: "Ignore the local environment registry.") var noRegistry = false
        @OptionGroup var display: DisplayOptions

        func inventory(for manifest: ManifestDocument? = nil) async throws -> Inventory {
            let supported = await PackageScanner.shared.availableProviderIDs()
            if let unknown = provider.first(where: { !supported.contains($0) }) {
                throw ValidationError("Unknown provider '\(unknown)'. Available providers: \(supported.joined(separator: ", ")).")
            }
            let scope = provider.isEmpty ? manifest.map { Array(Set($0.packages.map(\.provider))).sorted() } ?? supported : provider
            let entries = noRegistry ? [] : try ScanRegistry.entries()
            let options = ScanOptions(extraEnvironmentPaths: entries.filter { $0.kind != .workspace && $0.invalidReason == nil }.map(\.path))
            let results = await PackageScanner.shared.scan(providerIDs: scope, options: options)
            return Inventory(scope: scope, options: options, entries: entries, results: results)
        }

        func check(upgradeMismatch: Bool = false, pinVersions: Bool = false) async throws -> (ManifestCheckDocument, Inventory) {
            let manifest = try ManifestStore.load(from: URL(fileURLWithPath: file))
            let inventory = try await inventory(for: manifest)
            let report = try await ManifestPlanner.check(manifest, file: file, results: inventory.results, providers: provider,
                                                         upgradeMismatch: upgradeMismatch, pinVersions: pinVersions)
            return (report, inventory)
        }
    }

    struct Inventory: Sendable {
        let scope: [String]
        let options: ScanOptions
        let entries: [RegistryEntry]
        let results: [PackageScanResult]

        func snapshot() async -> SnapshotDocument {
            let scans = await PackageScanner.shared.scan(providerIDs: scope, options: options)
            return SnapshotDocument(scope: scans.map(\.providerID), providers: scans.map(ProviderScanRecord.init))
        }
    }

    struct Export: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Write a portable package manifest.")
        @OptionGroup var inputs: Inputs
        @Flag(help: "Include dependencies and bootstrap packages.") var includeAll = false

        func run() async throws {
            let inventory = try await inputs.inventory()
            let metadata = includeAll ? DependencyCollectionResult(byInstanceId: [:])
                : await DependencyCollector().collect(for: inventory.results.filter { ["pip", "gem", "homebrew_formula"].contains($0.providerID) })
            let manifest = ManifestExporter.export(results: inventory.results, metadata: metadata, registeredEntries: inventory.entries,
                                                   includeAll: includeAll)
            try ManifestStore.save(manifest, to: URL(fileURLWithPath: inputs.file))
            let receipt = ManifestExportedDocument(file: inputs.file, manifest: manifest)
            if inputs.display.json { try CLIOutput.json(receipt) } else { try CLIOutput.text(TextFormatter.manifestExport(receipt)) }
        }
    }

    struct Check: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Compare a manifest with local packages and environments.")
        @OptionGroup var inputs: Inputs

        func run() async throws {
            let (report, _) = try await inputs.check()
            if inputs.display.json { try CLIOutput.json(report) } else { try CLIOutput.text(TextFormatter.manifestCheck(report)) }
        }
    }

    struct Sync: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Plan or apply missing package installations.")
        @OptionGroup var inputs: Inputs
        @Flag(help: "Upgrade packages whose installed versions differ.") var upgradeMismatch = false
        @Flag(help: "Request manifest versions for supported installs.") var pinVersions = false
        @Flag(help: "Execute the planned operations.") var apply = false
        @Flag(help: "Override guards on executable blocked steps.") var force = false
        @Flag(help: "Skip before/after snapshots and the on-disk receipt.") var noAuditSnapshot = false

        func run() async throws {
            let (report, inventory) = try await inputs.check(upgradeMismatch: upgradeMismatch, pinVersions: pinVersions)
            guard apply else {
                if inputs.display.json { try CLIOutput.json(report.plan) } else { try CLIOutput.text(TextFormatter.operationPlan(report.plan)) }
                return
            }
            let auditor = OperationAuditor { await inventory.snapshot() }
            let receipt = try await OperationExecutor(auditor: auditor).apply(report.plan, force: force, audit: !noAuditSnapshot)
            if inputs.display.json { try CLIOutput.json(receipt) } else { try CLIOutput.text(TextFormatter.operationReceipt(receipt)) }
            if receipt.status != .succeeded { throw ExitCode.failure }
        }
    }
}
