import ArgumentParser
import SweepPkgCore

struct SizeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "size",
        abstract: "Measure installed packages and their dependencies.",
        discussion: """
            Limit the ranking with --top. The summary still counts space across the full scan.

              sweep-pkg size --top 10
            """
    )

    @Option(help: ArgumentHelp("Show only the top N largest packages.", valueName: "n")) var top: Int?
    @OptionGroup var selection: ProviderOptions
    @OptionGroup var display: DisplayOptions

    func run() async throws {
        if let top, top < 1 {
            throw ValidationError("--top must be a positive integer.")
        }
        let results = try await selection.scanResults()
        let deps = await DependencyCollector().collect(for: results)
        let graph = DependencyGraph(results: results, metadata: deps)
        let report = await DiskUsageAnalyzer.analyze(results: results, graph: graph, warnings: deps.warnings)
        let document = SizeDocument(report: report, top: top)
        CLIOutput.scanDiagnostics(results, style: display.stderr)
        if display.json {
            try CLIOutput.json(document)
        } else {
            report.warnings.forEach(CLIOutput.error)
            try CLIOutput.text(TextFormatter.size(document, style: display.stdout))
        }
        try selection.enforceStrictIfNeeded(results)
    }
}
