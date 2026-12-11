import ArgumentParser
import SweepPkgCore

struct ProvidersCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "providers",
        abstract: "Show supported package managers and their availability.",
        discussion: """
            Look up each tool on PATH without scanning its packages.

              sweep-pkg providers --json
            """
    )

    @OptionGroup var display: DisplayOptions

    func run() async throws {
        let providers = await PackageScanner.shared.providersSnapshot().map(ProviderAvailability.init)
        if display.json {
            try CLIOutput.json(ProvidersDocument(providers: providers))
        } else {
            try CLIOutput.text(TextFormatter.providers(providers, style: display.stdout))
        }
    }
}
