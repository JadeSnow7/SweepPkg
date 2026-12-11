import ArgumentParser
import Foundation
import SweepPkgCore

struct DoctorCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Find missing paths and broken symbolic links.",
        discussion: """
            Scan live installations, or check the paths recorded in a saved snapshot against this machine.
            The exit code is 0 even when broken paths are found. For automation, inspect summary.issueCount in --json output.

              sweep-pkg doctor --snapshot before.json
            """
    )

    @Option(name: .customLong("snapshot"), help: ArgumentHelp(
        "Check paths recorded in an existing snapshot file instead of live scanning.", valueName: "file"
    ), completion: .file(extensions: ["json"])) var snapshot: String?
    @OptionGroup var selection: ProviderOptions
    @OptionGroup var display: DisplayOptions

    func run() async throws {
        let results: [PackageScanResult]
        let document: DoctorDocument
        if let snapshot {
            guard selection.provider.isEmpty, selection.envPath.isEmpty, !selection.currentEnvOnly,
                  !selection.onlyEnvPath, !selection.strict else {
                throw ValidationError("Cannot combine --snapshot with --provider, --env-path, --only-env-path, --current-env-only, or --strict.")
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
