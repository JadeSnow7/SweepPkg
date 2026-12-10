import ArgumentParser
import SweepPkgCore

struct DuplicatesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "duplicates", abstract: "Find duplicate package installations.")

    @OptionGroup var selection: ProviderOptions
    @Flag(help: "Output JSON.") var json = false

    func run() async throws {
        let results = try await selection.scanResults()
        let document = DuplicatesDocument(results: results)
        CLIOutput.scanDiagnostics(results)
        if json {
            try CLIOutput.json(document)
        } else {
            try CLIOutput.text(TextFormatter.duplicates(document))
        }
    }
}
