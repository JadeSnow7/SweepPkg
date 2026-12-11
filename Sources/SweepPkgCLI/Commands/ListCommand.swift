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

    @OptionGroup var selection: ProviderOptions
    @OptionGroup var display: DisplayOptions

    func run() async throws {
        let results = try await selection.scanResults()
        let providers = results.map { ProviderScanRecord($0) }
        if display.json {
            try CLIOutput.json(ListDocument(providers: providers))
        } else {
            try CLIOutput.packages(providers, display: display)
        }
        try selection.enforceStrictIfNeeded(results)
    }
}
