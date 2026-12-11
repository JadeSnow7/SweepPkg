import ArgumentParser
import Foundation
import SweepPkgCore

struct GraphCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "graph", abstract: "Export a dependency graph from a scan or two snapshots.")

    @OptionGroup var selection: ProviderOptions
    @OptionGroup var display: DisplayOptions
    @Flag(help: "Skip disk usage measurement during the scan.") var noSize = false
    @Option(parsing: .upToNextOption, help: ArgumentHelp("Compare two snapshots in chronological order.", valueName: "snapshot"),
            completion: .file(extensions: ["json"]))
    var diff: [String] = []

    func validate() throws {
        if !diff.isEmpty {
            guard diff.count == 2 else { throw ValidationError("--diff requires <before.json> <after.json>.") }
            guard selection.provider.isEmpty && selection.envPath.isEmpty && !selection.currentEnvOnly && !selection.onlyEnvPath else {
                throw ValidationError("--diff cannot be combined with live scan filters.")
            }
        }
    }

    func run() async throws {
        let document: GraphDocument
        var results = [PackageScanResult]()
        if diff.isEmpty {
            results = try await selection.scanResults()
            let metadata = await DependencyCollector().collect(for: results)
            let graph = DependencyGraph(results: results, metadata: metadata)
            let sizes = noSize ? nil : await DiskUsageAnalyzer.analyze(results: results, graph: graph)
            document = GraphDocument(results: results, graph: graph, sizes: sizes, warnings: metadata.warnings)
            CLIOutput.scanDiagnostics(results, style: display.stderr)
        } else {
            document = try GraphDocument(before: SnapshotStore.load(from: URL(fileURLWithPath: diff[0])),
                                         after: SnapshotStore.load(from: URL(fileURLWithPath: diff[1])),
                                         beforeFile: diff[0], afterFile: diff[1])
        }
        if display.json {
            try CLIOutput.json(document)
        } else {
            document.warnings.forEach(CLIOutput.error)
            try CLIOutput.text(TextFormatter.graph(document, style: display.stdout))
        }
        try selection.enforceStrictIfNeeded(results)
    }
}
