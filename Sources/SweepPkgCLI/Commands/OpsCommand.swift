import ArgumentParser
import Foundation
import SweepPkgCore

struct OpsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ops", abstract: "Plan or apply guarded package operations.",
                                                    subcommands: [Install.self, Upgrade.self, Uninstall.self, Autoremove.self])

    struct Options: ParsableArguments {
        @Flag(help: "Execute the planned native command.") var apply = false
        @Flag(help: "Skip before and after snapshots and the on-disk receipt.") var noAuditSnapshot = false
        @Flag(help: "Ignore registered environments.") var noRegistry = false
        @OptionGroup var display: DisplayOptions

        func run(_ action: PackageOperation, name: String? = nil, provider: String?, env: String? = nil,
                 version: String? = nil, instanceId: String? = nil, force: Bool = false) async throws {
            do { try PackageOperator.validate(action, name: name, provider: provider, version: version) }
            catch let error as OperationInputError { throw ValidationError(error.message) }
            let scanner = PackageScanner.shared
            let ids = await scanner.availableProviderIDs()
            let registered = noRegistry ? [] : try ScanRegistry.checkedEntries().filter { $0.kind != .workspace }
            let selector = env.map { value in
                if let entry = registered.first(where: { $0.id == value }) { return entry.path }
                if FileManager.default.fileExists(atPath: value) { return URL(fileURLWithPath: value).standardizedFileURL.path }
                return value
            }
            var paths = registered.map(\.path)
            if let selector, selector.hasPrefix("/"), !paths.contains(selector) { paths.append(selector) }
            let options = ScanOptions(extraEnvironmentPaths: paths)
            var scope = provider.map { [$0] } ?? (action == .autoremove ? ["homebrew_formula"] : ids)
            if scope.contains("homebrew_formula") && (action == .uninstall || action == .autoremove) {
                for runtime in ["npm", "pip"] where !scope.contains(runtime) { scope.append(runtime) }
            }
            let results = await scanner.scan(providerIDs: scope, options: options)
            let targetProvider = provider ?? (action == .autoremove ? "homebrew_formula" : nil)
            let targetScans = results.filter { targetProvider == nil || $0.providerID == targetProvider }
            let metadata = action == .uninstall || action == .autoremove
                ? await DependencyCollector().collect(for: targetScans) : DependencyCollectionResult(byInstanceId: [:])
            let plan: OperationPlanDocument
            do {
                plan = try await PackageOperator(results: results, metadata: metadata)
                    .plan(action, name: name, provider: provider, env: selector, version: version, instanceId: instanceId)
            } catch let error as OperationInputError { throw ValidationError(error.message) }
            guard apply else {
                if display.json { try CLIOutput.json(plan) } else { try CLIOutput.text(TextFormatter.operationPlan(plan)) }
                return
            }
            let auditScope = scope
            let auditor = OperationAuditor {
                let scans = await scanner.scan(providerIDs: auditScope, options: options)
                return SnapshotDocument(scope: scans.map(\.providerID), providers: scans.map(ProviderScanRecord.init))
            }
            let receipt = try await OperationExecutor(auditor: auditor).apply(plan, force: force, audit: !noAuditSnapshot)
            if display.json { try CLIOutput.json(receipt) } else { try CLIOutput.text(TextFormatter.operationReceipt(receipt)) }
            if receipt.status != .succeeded { throw ExitCode.failure }
        }
    }

    struct Install: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Install a package in the selected provider.")
        @Argument var name: String
        @Option(help: "Provider ID.") var provider: String
        @Option(help: "Environment ID, root, or executable path.") var env: String?
        @Option(help: "Version to install.") var version: String?
        @OptionGroup var options: Options
        func run() async throws { try await options.run(.install, name: name, provider: provider, env: env, version: version) }
    }

    struct Upgrade: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Upgrade an installed package.")
        @Argument var name: String
        @Option var provider: String?
        @Option var env: String?
        @OptionGroup var options: Options
        func run() async throws { try await options.run(.upgrade, name: name, provider: provider, env: env) }
    }

    struct Uninstall: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Uninstall a specific package instance.")
        @Argument var name: String
        @Option var provider: String?
        @Option var env: String?
        @Option var instanceId: String?
        @Flag(help: "Override dependency and runtime impact guards.") var force = false
        @OptionGroup var options: Options
        func run() async throws {
            try await options.run(.uninstall, name: name, provider: provider, env: env, instanceId: instanceId, force: force)
        }
    }

    struct Autoremove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove unused Homebrew dependency formulae.")
        @Option var provider: String?
        @Flag(help: "Override runtime impact guards.") var force = false
        @OptionGroup var options: Options
        func run() async throws { try await options.run(.autoremove, provider: provider, force: force) }
    }
}
