import ArgumentParser
import SweepPkgCore

struct ReclaimCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "reclaim", abstract: "Report reclaimable space and the evidence for each suggestion.")

    @Option(help: "Scan this directory (repeatable). Defaults to the current directory.", completion: .directory)
    var root: [String] = []
    @Flag(name: .customLong("no-ai-roots"), help: "Skip automatic T3, Codex and Cursor worktree roots.") var noAIRoots = false
    @Option(parsing: .unconditional, help: "Minimum days idle for worktrees and artifacts to be safe.") var staleDays = 14
    @Option(parsing: .unconditional, help: "Maximum items to show (0 shows all).") var top = 20
    @Option(name: .customLong("min-mb"), parsing: .unconditional, help: "Minimum item size in MiB.") var minMB: Int64 = 0
    @Flag(help: "Skip the package manager scan.") var noPackages = false
    @Flag(help: "Show only safe items. Totals include all qualifying items.") var onlySafe = false
    @OptionGroup var display: DisplayOptions

    func validate() throws {
        if staleDays < 0 { throw ValidationError("--stale-days must be zero or greater.") }
        if top < 0 { throw ValidationError("--top must be zero or greater.") }
        if !(0...(Int64.max / 1_048_576)).contains(minMB) {
            throw ValidationError("--min-mb must be a nonnegative size representable in bytes.")
        }
    }

    func run() async throws {
        let document = await ReclaimAnalyzer().analyze(roots: root, includeAIRoots: !noAIRoots,
            staleDaysThreshold: staleDays, top: top, minBytes: minMB * 1_048_576, includePackages: !noPackages, onlySafe: onlySafe)
        if display.json {
            try CLIOutput.json(document)
        } else {
            document.warnings.forEach(CLIOutput.error)
            try CLIOutput.text(TextFormatter.reclaim(document, style: display.stdout))
        }
    }
}
