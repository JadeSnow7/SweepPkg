import ArgumentParser
import SweepPkgCore

struct SearchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "search", abstract: "Find installed packages by name.")

    @Argument(help: "Case-insensitive substring to find.") var keyword: String
    @OptionGroup var selection: ProviderOptions
    @Flag(help: "Output JSON.") var json = false

    func run() async throws {
        let result = try await SearchDocument(query: keyword, providers: selection.scan())
        if json {
            try CLIOutput.json(result)
        } else {
            try CLIOutput.packages(result.providers)
        }
    }
}
