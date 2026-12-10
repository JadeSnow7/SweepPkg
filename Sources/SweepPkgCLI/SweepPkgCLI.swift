import ArgumentParser
import Foundation
import SweepPkgCore

@main
struct SweepPkgCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sweep-pkg",
        abstract: "Inspect installed packages and compare package snapshots.",
        version: SweepPkgVersion.current,
        subcommands: [
            ProvidersCommand.self, ListCommand.self, SearchCommand.self, SnapshotCommand.self,
            DepsCommand.self, DuplicatesCommand.self, DoctorCommand.self, SizeCommand.self,
        ]
    )

    func run() async throws {
        throw ValidationError("Missing subcommand. Choose providers, list, search, snapshot, deps, duplicates, doctor, or size.")
    }

    static func main() async {
        do {
            var command = try parseAsRoot()
            if var asyncCommand = command as? any AsyncParsableCommand {
                try await asyncCommand.run()
            } else {
                try command.run()
            }
        } catch {
            let code = exitCode(for: error)
            if code == .success {
                // ArgumentParser handles help and version on stdout.
                exit(withError: error)
            }
            CLIOutput.error(fullMessage(for: error, columns: nil))
            Foundation.exit(code == .validationFailure ? 2 : 1)
        }
    }
}
