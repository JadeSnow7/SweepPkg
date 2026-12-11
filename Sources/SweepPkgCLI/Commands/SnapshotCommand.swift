import ArgumentParser

struct SnapshotCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "snapshot", abstract: "Save or compare package snapshots.",
        subcommands: [SaveCommand.self, DiffCommand.self]
    )

    func run() async throws {
        throw ValidationError("Missing snapshot subcommand. Choose save or diff. Run 'sweep-pkg snapshot --help' for usage.")
    }
}
