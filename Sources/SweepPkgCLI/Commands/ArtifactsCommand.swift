import ArgumentParser
import SweepPkgCore

struct ArtifactsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "artifacts", abstract: "Inspect project build artifacts and local dependencies.")

    @Option(help: "Scan this directory (repeatable). Defaults to registered workspaces or the current directory.", completion: .directory)
    var root: [String] = []
    @Option(parsing: .unconditional, help: "Maximum discovery depth within each root.") var maxDepth = 4
    @Option(parsing: .unconditional, help: "Minimum days idle for rebuildable artifacts to be safe.") var staleDays = 14
    @Option(name: .customLong("min-mb"), parsing: .unconditional, help: "Minimum artifact size in MiB.") var minMB: Int64 = 0
    @Flag(help: "Show safe and caution entries. Summary includes all artifacts meeting the size threshold.") var onlyReclaimable = false
    @Flag(help: "Ignore the environment registry.") var noRegistry = false
    @OptionGroup var display: DisplayOptions

    func validate() throws {
        if maxDepth < 0 { throw ValidationError("--max-depth must be zero or greater.") }
        if staleDays < 0 { throw ValidationError("--stale-days must be zero or greater.") }
        if !(0...(Int64.max / 1_048_576)).contains(minMB) { throw ValidationError("--min-mb must be a nonnegative size representable in bytes.") }
    }

    func run() throws {
        let document = ArtifactsAnalyzer().analyze(roots: ScanRegistry.roots(root, noRegistry: noRegistry), maxDepth: maxDepth, staleDaysThreshold: staleDays,
                                                  minBytes: minMB * 1_048_576, onlyReclaimable: onlyReclaimable)
        if display.json {
            try CLIOutput.json(document)
        } else {
            document.warnings.forEach(CLIOutput.error)
            try CLIOutput.text(TextFormatter.artifacts(document, style: display.stdout))
        }
    }
}
