import ArgumentParser
import SweepPkgCore

struct DuplicatesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "duplicates", abstract: "Find duplicate package installations.")

    @OptionGroup var selection: ProviderOptions
    @OptionGroup var display: DisplayOptions

    func run() async throws {
        let results = try await selection.scanResults()
        let document = DuplicatesDocument(results: results)
        CLIOutput.scanDiagnostics(results, style: display.stderr)
        if display.json {
            try CLIOutput.json(document)
        } else {
            try CLIOutput.text(TextFormatter.duplicates(document, style: display.stdout))
        }
        try selection.enforceStrictIfNeeded(results)
    }
}
