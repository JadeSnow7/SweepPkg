import ArgumentParser
import SweepPkgCore

struct DepsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "deps", abstract: "Inspect dependencies and removal impact.")

    @Argument(help: "Optional package name to inspect dependencies and removal impact.") var package: String?
    @Flag(help: "List top-level packages with no dependents.") var leaves = false
    @OptionGroup var selection: ProviderOptions
    @Flag(help: "Output JSON.") var json = false

    func run() async throws {
        if package != nil && leaves {
            throw ValidationError("Cannot combine a package name with --leaves.")
        }
        let results = try await selection.scanResults()
        let deps = await DependencyCollector().collect(for: results)
        let graph = DependencyGraph(results: results, metadata: deps)
        let document = DepsDocument(graph: graph, query: package, warnings: deps.warnings)
        CLIOutput.scanDiagnostics(results)
        if json {
            try CLIOutput.json(document)
        } else {
            deps.warnings.forEach(CLIOutput.error)
            try CLIOutput.text(TextFormatter.deps(document))
        }
    }
}
