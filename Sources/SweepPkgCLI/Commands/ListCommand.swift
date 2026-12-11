import ArgumentParser
import SweepPkgCore

struct ListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List installed packages by provider and environment.",
        discussion: """
            Select a provider to see each installed version and its environment.

              sweep-pkg list --provider pip
            """
    )

    @Flag(help: "Show only per-provider and per-environment package counts without listing individual packages.")
    var summary = false
    @OptionGroup var selection: ProviderOptions
    @OptionGroup var display: DisplayOptions

    func run() async throws {
        let results = try await selection.scanResults()
        if summary {
            let document = ListSummaryDocument(results: results)
            if display.json {
                try CLIOutput.json(document)
            } else {
                try CLIOutput.text(TextFormatter.listSummary(document, style: display.stdout))
                CLIOutput.scanDiagnostics(results, style: display.stderr)
            }
        } else {
            let providers = results.map(ProviderScanRecord.init)
            if display.json {
                try CLIOutput.json(ListDocument(providers: providers))
            } else {
                try CLIOutput.packages(providers, display: display)
            }
        }
        try selection.enforceStrictIfNeeded(results)
    }
}
