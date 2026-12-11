import ArgumentParser
import Foundation
import SweepPkgCore

@main
struct SweepPkgCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sweep-pkg",
        abstract: "Inspect installed packages and compare package snapshots.",
        discussion: """
            Start with providers to see which package managers are available, then list packages for one of them.

              sweep-pkg providers
              sweep-pkg list --provider npm
            """,
        version: SweepPkgVersion.current,
        subcommands: [
            ProvidersCommand.self, ListCommand.self, SearchCommand.self, SnapshotCommand.self,
            DepsCommand.self, DuplicatesCommand.self, DoctorCommand.self, SizeCommand.self,
            GraphCommand.self, MemoryCommand.self, WorktreesCommand.self,
            ArtifactsCommand.self, CachesCommand.self, DiskCommand.self, ReclaimCommand.self, CompletionCommand.self,
        ]
    )

    func run() async throws {
        throw ValidationError("Missing subcommand. Choose providers, list, search, snapshot, deps, duplicates, doctor, size, graph, memory, worktrees, artifacts, caches, disk, reclaim, or completion. "
            + "Run 'sweep-pkg --help' for usage.")
    }

    static func main() async {
        do {
            var command = try parseAsRoot()
            if var asyncCommand = command as? any AsyncParsableCommand {
                try await asyncCommand.run()
            } else {
                try command.run()
            }
        } catch let error as SnapshotError {
            let hint: String
            switch error {
            case .cannotRead:
                hint = "Verify the path or create a snapshot with 'sweep-pkg snapshot save <file>'."
            case .cannotWrite:
                hint = "Verify that the parent directory exists and is writable."
            case .invalidDocument, .unexpectedKind:
                hint = "Pass a snapshot JSON file created by 'sweep-pkg snapshot save'."
            case .unsupportedSchemaVersion:
                hint = "Upgrade sweep-pkg to read newer snapshots, for example with 'brew upgrade sweep-pkg'."
            }
            CLIOutput.error("\(error.localizedDescription)\n\(hint)")
            Foundation.exit(1)
        } catch let error as StrictScanFailure {
            CLIOutput.error(error.localizedDescription)
            Foundation.exit(1)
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
