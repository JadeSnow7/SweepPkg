import ArgumentParser
import SweepPkgCore

struct ProviderOptions: ParsableArguments {
    @Option(help: ArgumentHelp("Scan this provider. Repeat to select several.", valueName: "id"))
    var provider: [String] = []

    func scan() async throws -> [ProviderScanRecord] {
        let scanner = PackageScanner.shared
        let ids = await scanner.availableProviderIDs()
        if let unknown = provider.first(where: { !ids.contains($0) }) {
            throw ValidationError("Unknown provider '\(unknown)'. Available providers: \(ids.joined(separator: ", ")).")
        }
        // The v1 CLI and snapshot format describe a single environment per provider.
        return await scanner.scan(
            providerIDs: provider.isEmpty ? ids : provider, options: ScanOptions(includeMultipleEnvironments: false)
        ).map(ProviderScanRecord.init)
    }
}
