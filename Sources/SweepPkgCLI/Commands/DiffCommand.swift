import ArgumentParser
import Foundation
import SweepPkgCore

struct DiffCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "diff",
        abstract: "Compare packages and dependencies in two snapshots.",
        discussion: """
            Pass the older file first to see additions, removals, and changes since that snapshot.
            A successful comparison exits with code 0 regardless of changes or incomparable entries.
            For automation, inspect summary in --json output.

              sweep-pkg snapshot diff before.json after.json
            """
    )

    @Argument(help: "Earlier snapshot file.", completion: .file(extensions: ["json"])) var before: String
    @Argument(help: "Later snapshot file.", completion: .file(extensions: ["json"])) var after: String
    @OptionGroup var display: DisplayOptions

    func run() throws {
        let diff = try SnapshotDiffer.compare(
            before: SnapshotStore.load(from: URL(fileURLWithPath: before)),
            after: SnapshotStore.load(from: URL(fileURLWithPath: after)),
            beforeFile: before, afterFile: after
        )
        if display.json {
            try CLIOutput.json(diff)
        } else {
            try CLIOutput.text(TextFormatter.diff(diff, style: display.stdout))
        }
    }
}
