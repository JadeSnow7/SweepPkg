import ArgumentParser
import SweepPkgCore

struct ListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List installed packages.")

    @OptionGroup var selection: ProviderOptions
    @Flag(help: "Output JSON.") var json = false

    func run() async throws {
        let providers = try await selection.scan()
        if json {
            try CLIOutput.json(ListDocument(providers: providers))
        } else {
            try CLIOutput.packages(providers)
        }
    }
}
