import ArgumentParser
import SweepPkgCore

struct WorktreesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "worktrees", abstract: "Audit Git worktrees and their disk usage.")

    @Option(help: "Scan this directory (repeatable). Defaults to registered workspaces or the current directory.", completion: .directory)
    var root: [String] = []
    @Flag(name: .customLong("no-ai-roots"), help: "Skip automatic T3, Codex and Cursor worktree roots.") var noAIRoots = false
    @Option(parsing: .unconditional, help: "Maximum discovery depth within each root.") var maxDepth = 3
    @Option(parsing: .unconditional, help: "Minimum days idle for a clean, merged worktree to be reclaimable.") var staleDays = 14
    @Flag(help: "Show safe and caution entries. Summary counts include all worktrees.") var onlyReclaimable = false
    @Flag(help: "Ignore the environment registry.") var noRegistry = false
    @OptionGroup var display: DisplayOptions

    func validate() throws {
        if maxDepth < 0 { throw ValidationError("--max-depth must be zero or greater.") }
        if staleDays < 0 { throw ValidationError("--stale-days must be zero or greater.") }
    }

    func run() async throws {
        let document = await WorktreeAnalyzer().analyze(roots: ScanRegistry.roots(root, noRegistry: noRegistry), includeAIRoots: !noAIRoots, maxDepth: maxDepth,
                                                        staleDaysThreshold: staleDays, onlyReclaimable: onlyReclaimable)
        if display.json {
            try CLIOutput.json(document)
        } else {
            document.warnings.forEach(CLIOutput.error)
            try CLIOutput.text(TextFormatter.worktrees(document, style: display.stdout))
        }
    }
}
