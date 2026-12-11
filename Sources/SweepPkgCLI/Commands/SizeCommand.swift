import ArgumentParser
import SweepPkgCore

extension SizeSortMetric: ExpressibleByArgument {}

struct SizeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "size",
        abstract: "Measure installed packages and their dependencies.",
        discussion: """
            Use --top to rank packages by --sort, defaulting to ownBytes in descending order.
            The summary still counts space across the full scan, including when querying a single package.

              sweep-pkg size --top 10
              sweep-pkg size openjdk@17 --provider homebrew_formula --json
            """
    )

    @Argument(help: "Optional package name to inspect disk attribution for.") var package: String?
    @Option(help: "Sort packages by own, exclusive, or closure bytes (default: own).") var sort: SizeSortMetric = .own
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
        let document = SizeDocument(report: report, query: package, sort: sort, top: top)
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
