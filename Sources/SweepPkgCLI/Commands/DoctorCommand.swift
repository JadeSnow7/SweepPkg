import ArgumentParser
import Foundation
import SweepPkgCore

struct DoctorCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "doctor", abstract: "Check package and environment paths.")

    @Option(name: .customLong("snapshot"), help: ArgumentHelp(
        "Check paths recorded in an existing snapshot file instead of live scanning.", valueName: "file"
    )) var snapshot: String?
    @OptionGroup var selection: ProviderOptions
    @Flag(help: "Output JSON.") var json = false

    func run() async throws {
        let document: DoctorDocument
        if let snapshot {
            guard selection.provider.isEmpty, selection.envPath.isEmpty, !selection.currentEnvOnly else {
                throw ValidationError("Cannot combine --snapshot with --provider, --env-path, or --current-env-only.")
            }
            let loaded = try SnapshotStore.load(from: URL(fileURLWithPath: snapshot))
            document = DoctorDocument(snapshot: loaded, snapshotFile: snapshot)
        } else {
            let results = try await selection.scanResults()
            CLIOutput.scanDiagnostics(results)
            document = DoctorDocument(results: results)
        }
        if json {
            try CLIOutput.json(document)
        } else {
            try CLIOutput.text(TextFormatter.doctor(document))
        }
    }
}
