import ArgumentParser
import SweepPkgCore

struct SearchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "search",
        abstract: "Search installed packages by name.",
        discussion: """
            Match any part of a package name, ignoring case.

              sweep-pkg search type --provider npm
            """
    )

    @Argument(help: "Case-insensitive substring to find.") var keyword: String
    @OptionGroup var selection: ProviderOptions
    @OptionGroup var display: DisplayOptions

    func run() async throws {
        let results = try await selection.scanResults()
        let result = SearchDocument(query: keyword, providers: results.map { ProviderScanRecord($0) })
        if display.json {
            try CLIOutput.json(result)
        } else {
            try CLIOutput.packages(result.providers, display: display)
        }
        try selection.enforceStrictIfNeeded(results)
    }
}
