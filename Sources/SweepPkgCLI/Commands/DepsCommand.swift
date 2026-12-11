import ArgumentParser
import SweepPkgCore

struct DepsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "deps",
        abstract: "Inspect package dependencies and removal impact.",
        discussion: """
            Supply a name to see what depends on it. Omit the name to list packages with no dependents.
            In JSON output, transitiveDependents includes direct dependents.

              sweep-pkg deps openssl@3 --provider homebrew_formula
            """
    )

    @Argument(help: "Optional package name to inspect dependencies and removal impact.") var package: String?
    @Flag(help: "List top-level packages with no dependents.") var leaves = false
    @OptionGroup var selection: ProviderOptions
    @OptionGroup var display: DisplayOptions

    func run() async throws {
        if package != nil && leaves {
            throw ValidationError("Cannot combine a package name with --leaves.")
        }
        let results = try await selection.scanResults()
        let deps = await DependencyCollector().collect(for: results)
        let graph = DependencyGraph(results: results, metadata: deps)
        let document = DepsDocument(graph: graph, query: package, warnings: deps.warnings)
        CLIOutput.scanDiagnostics(results, style: display.stderr)
        if display.json {
            try CLIOutput.json(document)
        } else {
            deps.warnings.forEach(CLIOutput.error)
            try CLIOutput.text(TextFormatter.deps(document, style: display.stdout))
        }
        try selection.enforceStrictIfNeeded(results)
    }
}
