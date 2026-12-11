import ArgumentParser
import Foundation
import SweepPkgCore

struct DoctorCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "doctor", abstract: "Check package and environment paths.")

    @Option(name: .customLong("snapshot"), help: ArgumentHelp(
        "Check paths recorded in an existing snapshot file instead of live scanning.", valueName: "file"
    )) var snapshot: String?
    @OptionGroup var selection: ProviderOptions
    @OptionGroup var display: DisplayOptions

    func run() async throws {
        let results: [PackageScanResult]
        let document: DoctorDocument
        if let snapshot {
            guard selection.provider.isEmpty, selection.envPath.isEmpty, !selection.currentEnvOnly, !selection.strict else {
                throw ValidationError("Cannot combine --snapshot with --provider, --env-path, --current-env-only, or --strict.")
            }
            results = []
            let loaded = try SnapshotStore.load(from: URL(fileURLWithPath: snapshot))
            document = DoctorDocument(snapshot: loaded, snapshotFile: snapshot)
        } else {
            results = try await selection.scanResults()
            CLIOutput.scanDiagnostics(results, style: display.stderr)
            document = DoctorDocument(results: results)
        }
        if display.json {
            try CLIOutput.json(document)
        } else {
            try CLIOutput.text(TextFormatter.doctor(document, style: display.stdout))
        }
        try selection.enforceStrictIfNeeded(results)
    }
}
