import ArgumentParser

struct SnapshotCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "snapshot", abstract: "Save or compare package snapshots.",
        discussion: """
            Save a snapshot before and after changing packages, then compare the files.

              sweep-pkg snapshot save before.json
              sweep-pkg snapshot save after.json
              sweep-pkg snapshot diff before.json after.json
            """,
        subcommands: [SaveCommand.self, DiffCommand.self]
    )

    func run() async throws {
        throw ValidationError("Missing snapshot subcommand. Choose save or diff. Run 'sweep-pkg snapshot --help' for usage.")
    }
}
