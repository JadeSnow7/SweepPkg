import ArgumentParser
import Foundation
import SweepPkgCore

struct EnvCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "env", abstract: "Manage registered environments and workspaces.",
                                                   subcommands: [Add.self, List.self, Remove.self, Prune.self])

    private static func kind(_ value: String, defaultValue: String) throws -> RegistryKind? {
        if value == defaultValue { return nil }
        guard let kind = RegistryKind(rawValue: value) else {
            throw ValidationError("--kind must be one of \(defaultValue), python, node, workspace.")
        }
        return kind
    }

    private static func show(_ result: EnvMutationDocument, display: DisplayOptions) throws {
        if display.json { try CLIOutput.json(result) }
        else { try CLIOutput.text(TextFormatter.envMutation(result)) }
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Register an environment or workspace.")
        @Argument(help: "Path to register.", completion: .file()) var path: String
        @Option(help: "Kind: auto, python, node, or workspace.") var kind = "auto"
        @Option(help: "Display label for this entry.") var label: String?
        @OptionGroup var display: DisplayOptions

        func run() throws {
            let result = try EnvironmentRegistryStore().add(path: path, kind: EnvCommand.kind(kind, defaultValue: "auto"), label: label)
            try EnvCommand.show(result, display: display)
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List registered entries.")
        @Option(help: "Kind: all, python, node, or workspace.") var kind = "all"
        @Flag(help: "Check whether each registered path is still usable.") var check = false
        @OptionGroup var display: DisplayOptions

        func run() throws {
            let result = try EnvironmentRegistryStore().list(kind: EnvCommand.kind(kind, defaultValue: "all"), check: check)
            if display.json { try CLIOutput.json(result) }
            else { try CLIOutput.text(TextFormatter.envList(result, style: display.stdout)) }
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove a registration by ID or path.")
        @Argument var idOrPath: String
        @OptionGroup var display: DisplayOptions

        func run() throws {
            try EnvCommand.show(EnvironmentRegistryStore().remove(idOrPath), display: display)
        }
    }

    struct Prune: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Preview or remove invalid registrations.")
        @Flag(help: "Remove invalid entries from the registry.") var apply = false
        @OptionGroup var display: DisplayOptions

        func run() throws {
            try EnvCommand.show(EnvironmentRegistryStore().prune(apply: apply), display: display)
        }
    }
}

enum ScanRegistry {
    static func entries() throws -> [RegistryEntry] { try EnvironmentRegistryStore().load().entries }

    static func checkedEntries() throws -> [RegistryEntry] {
        try entries().filter { $0.invalidReason == nil }
    }

    static func validEntries() -> [RegistryEntry] {
        do { return try checkedEntries() }
        catch {
            CLIOutput.error("Warning: \(error.localizedDescription) Skipping the registry.")
            return []
        }
    }

    static func roots(_ explicit: [String], noRegistry: Bool) -> [String] {
        guard explicit.isEmpty && !noRegistry else { return explicit }
        return validEntries().filter { $0.kind == .workspace }.map(\.path)
    }
}
