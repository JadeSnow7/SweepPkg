import ArgumentParser
import Foundation
import SweepPkgCore

struct DiffCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "diff", abstract: "Compare two package snapshots.")

    @Argument(help: "Earlier snapshot file.") var before: String
    @Argument(help: "Later snapshot file.") var after: String
    @Flag(help: "Output JSON.") var json = false

    func run() throws {
        let diff = try SnapshotDiffer.compare(
            before: SnapshotStore.load(from: URL(fileURLWithPath: before)),
            after: SnapshotStore.load(from: URL(fileURLWithPath: after)),
            beforeFile: before, afterFile: after
        )
        if json {
            try CLIOutput.json(diff)
        } else {
            try CLIOutput.text(TextFormatter.diff(diff))
        }
    }
}
