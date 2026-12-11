import ArgumentParser
import SweepPkgCore

struct CachesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "caches", abstract: "Inspect package caches, AI caches and user data.")

    @Option(help: "Which entries to show: all, package_cache, ai_cache or ai_data.",
            completion: .list(CacheFilter.allCases.map(\.rawValue)), transform: { value in
                guard let filter = CacheFilter(rawValue: value) else { throw ValidationError("Unknown cache category '\(value)'.") }
                return filter
            })
    var category: CacheFilter = .all
    @Flag(help: "Include missing or empty cache locations.") var includeMissing = false
    @OptionGroup var display: DisplayOptions

    func run() throws {
        let document = CachesAnalyzer().analyze(categoryFilter: category, includeMissing: includeMissing)
        if display.json {
            try CLIOutput.json(document)
        } else {
            document.warnings.forEach(CLIOutput.error)
            try CLIOutput.text(TextFormatter.caches(document, style: display.stdout))
        }
    }
}
