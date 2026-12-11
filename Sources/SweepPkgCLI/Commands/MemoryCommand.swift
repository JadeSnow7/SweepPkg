import ArgumentParser
import SweepPkgCore

struct MemoryCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "memory", abstract: "Show one snapshot of system memory and resident process sizes.")

    @Option(parsing: .unconditional, help: "Show the N largest processes. Use zero to skip process collection.") var top = 10
    @OptionGroup var display: DisplayOptions

    func validate() throws {
        if top < 0 { throw ValidationError("--top must be zero or greater.") }
    }

    func run() async throws {
        let document = try await MemoryMonitor().snapshot(top: top)
        if display.json {
            try CLIOutput.json(document)
        } else {
            document.warnings.forEach(CLIOutput.error)
            try CLIOutput.text(TextFormatter.memory(document, style: display.stdout))
        }
    }
}
