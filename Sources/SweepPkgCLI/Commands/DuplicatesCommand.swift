import ArgumentParser
import SweepPkgCore

struct DuplicatesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "duplicates",
        abstract: "Find repeated installations of a package.",
        discussion: """
            Compare installations across versions, environments, and package managers.

              sweep-pkg duplicates --provider pip --provider npm
            """
    )

    @Flag(help: "Skip disk usage measurement.") var noSize = false
    @OptionGroup var selection: ProviderOptions
    @OptionGroup var display: DisplayOptions

    func run() async throws {
        let results = try await selection.scanResults()
        let metadata = await DependencyCollector().collect(for: results)
        let graph = DependencyGraph(results: results, metadata: metadata)
        let sizes = noSize ? nil : await DiskUsageAnalyzer.analyze(results: results, graph: graph)
        let document = DuplicatesDocument(results: results, graph: graph, sizes: sizes, warnings: metadata.warnings)
        CLIOutput.scanDiagnostics(results, style: display.stderr)
        if display.json {
            try CLIOutput.json(document)
        } else {
            try CLIOutput.text(TextFormatter.duplicates(document, style: display.stdout))
        }
        try selection.enforceStrictIfNeeded(results)
    }
}
