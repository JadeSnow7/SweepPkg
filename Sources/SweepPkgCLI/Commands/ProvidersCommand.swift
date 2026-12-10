import ArgumentParser
import SweepPkgCore

struct ProvidersCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "providers", abstract: "Show supported package managers.")

    @Flag(help: "Output JSON.") var json = false

    func run() async throws {
        let providers = await PackageScanner.shared.providersSnapshot().map(ProviderAvailability.init)
        if json {
            try CLIOutput.json(ProvidersDocument(providers: providers))
        } else {
            try CLIOutput.text(TextFormatter.providers(providers))
        }
    }
}
