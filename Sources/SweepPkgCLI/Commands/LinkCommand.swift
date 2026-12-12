import ArgumentParser
import Foundation
import SweepPkgCore

struct LinkCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "link", abstract: "Diagnose and manage executable links.",
                                                     subcommands: [Check.self, Repair.self, Switch.self, Relink.self])

    struct ScopeOptions: ParsableArguments {
        @Option(parsing: .upToNextOption, help: ArgumentHelp("Scan these directories.", valueName: "dir"), completion: .directory)
        var scope: [String] = []
        @Flag(help: "Ignore registered environments.") var noRegistry = false

        func validate() throws {
            for path in scope {
                var directory: ObjCBool = false
                guard !path.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue else {
                    throw ValidationError("--scope must name an existing directory: \(path)")
                }
            }
        }

        private var environmentPaths: [String] {
            noRegistry ? [] : ScanRegistry.validEntries().filter { $0.kind != .workspace }.map(\.path)
        }

        func analyzer() async -> LinkAnalyzer {
            let scans = await PackageScanner.shared.scanAll(options: ScanOptions(extraEnvironmentPaths: environmentPaths))
            return LinkAnalyzer(scanResults: scans)
        }

        func relinkScopes() throws -> [String] {
            if !scope.isEmpty { return scope }
            let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
            let dirs = (environmentPaths + [home + "/.local/bin"]).filter { path in
                var directory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
            }
            guard !dirs.isEmpty else { throw ValidationError("Pass --scope <dir> to select a directory to relink.") }
            return dirs
        }
    }

    struct ApplyOptions: ParsableArguments {
        @Flag(help: "Execute the plan.") var apply = false
        @Flag(help: "Override blocked steps when applying the plan.") var force = false

        func show(_ plan: OperationPlanDocument, display: DisplayOptions) async throws {
            if apply {
                let receipt = await LinkExecutor().apply(plan, force: force)
                if display.json { try CLIOutput.json(receipt) }
                else { try CLIOutput.text(TextFormatter.operationReceipt(receipt)) }
                if receipt.status != .succeeded { throw ExitCode.failure }
            } else {
                if display.json { try CLIOutput.json(plan) }
                else { try CLIOutput.text(TextFormatter.operationPlan(plan)) }
            }
        }
    }

    struct Check: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Check PATH shadowing, unlinked formulae, and broken symlinks.")
        @OptionGroup var scopes: ScopeOptions
        @OptionGroup var display: DisplayOptions

        func run() async throws {
            let report = await scopes.analyzer().check(scopes: scopes.scope)
            if display.json { try CLIOutput.json(report) }
            else { try CLIOutput.text(TextFormatter.linkCheck(report)) }
        }
    }

    struct Repair: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Link unlinked formulae and remove broken symlinks.")
        @OptionGroup var scopes: ScopeOptions
        @OptionGroup var execution: ApplyOptions
        @OptionGroup var display: DisplayOptions

        func run() async throws {
            let planner = await LinkPlanner(analyzer: scopes.analyzer())
            try await execution.show(planner.repair(scopes: scopes.scope), display: display)
        }
    }

    struct Switch: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Switch the linked Homebrew formula.")
        @Argument var formula: String
        @OptionGroup var execution: ApplyOptions
        @OptionGroup var display: DisplayOptions

        func run() async throws {
            try await execution.show(LinkPlanner().switchFormula(formula), display: display)
        }
    }

    struct Relink: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Rewrite symlinks after moving a directory.")
        @Option(help: "Original target prefix.") var from: String
        @Option(help: "New target prefix.") var to: String
        @Flag(help: "Permit new targets that do not exist.") var allowMissing = false
        @OptionGroup var scopes: ScopeOptions
        @OptionGroup var execution: ApplyOptions
        @OptionGroup var display: DisplayOptions

        func run() async throws {
            do {
                let plan = try LinkPlanner.relink(from: from, to: to, scopes: scopes.relinkScopes(), allowMissing: allowMissing)
                try await execution.show(plan, display: display)
            } catch let error as LinkInputError { throw ValidationError(error.message) }
        }
    }
}
