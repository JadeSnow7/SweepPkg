import ArgumentParser
import Foundation
import SweepPkgCore

struct SaveCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "save", abstract: "Write a package snapshot to a file.")

    @Argument(help: "Destination snapshot file.") var file: String
    @OptionGroup var selection: ProviderOptions

    func run() async throws {
        let providers = try await selection.scan()
        let snapshot = SnapshotDocument(scope: providers.map(\.id), providers: providers)
        try SnapshotStore.save(snapshot, to: URL(fileURLWithPath: file))
        let count = providers.reduce(0) { $0 + $1.packages.count }
        let scanned = providers.count { $0.status == .ok }
        let packagesLabel = count == 1 ? "package" : "packages"
        let providersLabel = scanned == 1 ? "provider" : "providers"
        CLIOutput.error("saved \(count) \(packagesLabel) from \(scanned) \(providersLabel) to \(file)")
    }
}
