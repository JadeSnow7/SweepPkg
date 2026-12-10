import ArgumentParser
import Foundation
import SweepPkgCore

struct ProviderOptions: ParsableArguments {
    @Option(help: ArgumentHelp("Scan this provider. Repeat to select several.", valueName: "id"))
    var provider: [String] = []

    @Option(name: .customLong("env-path"), help: ArgumentHelp(
        "Include an extra environment directory, project directory, or executable. Repeat to add several.", valueName: "path"
    ))
    var envPath: [String] = []

    @Flag(name: .customLong("current-env-only"), help: "Scan only the active environment on PATH.")
    var currentEnvOnly = false

    func scan() async throws -> [ProviderScanRecord] {
        try await scanResults().map { ProviderScanRecord($0) }
    }

    func scanResults() async throws -> [PackageScanResult] {
        let scanner = PackageScanner.shared
        let ids = await scanner.availableProviderIDs()
        if let unknown = provider.first(where: { !ids.contains($0) }) {
            throw ValidationError("Unknown provider '\(unknown)'. Available providers: \(ids.joined(separator: ", ")).")
        }
        let fileManager = FileManager.default
        let workingDirectory = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
        for path in envPath {
            let resolved = URL(fileURLWithPath: path, relativeTo: workingDirectory)
            guard fileManager.fileExists(atPath: resolved.path) else {
                throw ValidationError("Environment path does not exist: '\(path)'.")
            }
        }
        return await scanner.scan(
            providerIDs: provider.isEmpty ? ids : provider,
            options: ScanOptions(includeMultipleEnvironments: !currentEnvOnly, extraEnvironmentPaths: envPath)
        )
    }
}
