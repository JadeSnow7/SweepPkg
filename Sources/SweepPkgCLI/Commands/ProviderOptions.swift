import ArgumentParser
import Foundation
import SweepPkgCore

struct StrictScanFailure: LocalizedError {
    var errorDescription: String? {
        "Strict mode failed: one or more providers or environments returned failed or incomplete results. "
            + "Re-run without --strict or pass --provider to inspect partial output."
    }
}

struct ProviderOptions: ParsableArguments {
    @Option(
        help: ArgumentHelp("Scan this provider. Repeat to select several.", valueName: "id"),
        completion: .list(["homebrew_formula", "homebrew_cask", "npm", "pip", "gem", "cargo", "uv_tool"])
    )
    var provider: [String] = []

    @Option(name: .customLong("env-path"), help: ArgumentHelp(
        "Pass a virtual environment directory, project directory containing .venv/venv, or executable path. Repeat to add several.", valueName: "path"
    ), completion: .file())
    var envPath: [String] = []

    @Flag(name: .customLong("only-env-path"), help: "Scan only the environments passed via --env-path, skipping host auto-discovery.")
    var onlyEnvPath = false

    @Flag(name: .customLong("current-env-only"), help: "Scan only the active environment on PATH.")
    var currentEnvOnly = false

    @Flag(help: "Ignore registered environments.") var noRegistry = false

    @Flag(help: "Exit with code 1 if any scanned provider or environment fails or returns incomplete results.")
    var strict = false

    func enforceStrictIfNeeded(_ results: [PackageScanResult]) throws {
        guard strict else { return }
        func unsuccessful(_ status: PackageScanResult.Status, complete: Bool) -> Bool {
            if case .failed = status { return true }
            return !complete
        }
        for result in results {
            if unsuccessful(result.status, complete: result.isComplete) || result.environments.contains(where: {
                unsuccessful($0.status, complete: $0.isComplete)
            }) {
                throw StrictScanFailure()
            }
        }
    }

    func validate() throws {
        if onlyEnvPath && envPath.isEmpty {
            throw ValidationError("--only-env-path requires at least one --env-path.")
        }
        if onlyEnvPath && currentEnvOnly {
            throw ValidationError("Cannot combine --only-env-path with --current-env-only.")
        }
    }

    func scanResults() async throws -> [PackageScanResult] {
        let scanner = PackageScanner.shared
        let ids = await scanner.availableProviderIDs()
        if let unknown = provider.first(where: { !ids.contains($0) }) {
            let matches = Self.suggestions(for: unknown, ids: ids)
            let hint = matches.isEmpty ? "" : " Did you mean \(matches.joined(separator: " or "))?"
            throw ValidationError("Unknown provider '\(unknown)'.\(hint) Available providers: \(ids.joined(separator: ", ")).")
        }
        let fileManager = FileManager.default
        let workingDirectory = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
        for path in envPath {
            let resolved = URL(fileURLWithPath: path, relativeTo: workingDirectory)
            guard fileManager.fileExists(atPath: resolved.path) else {
                throw ValidationError("Environment path does not exist: '\(path)'. "
                    + "Pass a virtual environment directory, project directory containing .venv/venv, or executable path.")
            }
        }
        var paths = envPath
        if !noRegistry && !onlyEnvPath && !currentEnvOnly {
            var seen = Set(paths.map { URL(fileURLWithPath: $0).absoluteURL.standardized.path })
            for entry in ScanRegistry.validEntries() where entry.kind != .workspace && seen.insert(entry.path).inserted {
                paths.append(entry.path)
            }
        }
        return await scanner.scan(
            providerIDs: provider.isEmpty ? ids : provider,
            options: ScanOptions(includeMultipleEnvironments: !currentEnvOnly, extraEnvironmentPaths: paths,
                                 onlyExplicitEnvironments: onlyEnvPath)
        )
    }

    private static func suggestions(for input: String, ids: [String]) -> [String] {
        let query = input.lowercased()
        guard !query.isEmpty else { return [] }
        let aliases: [String]
        switch query {
        case "brew", "homebrew": aliases = ["homebrew_formula", "homebrew_cask"]
        case "formula": aliases = ["homebrew_formula"]
        case "cask": aliases = ["homebrew_cask"]
        case "uv": aliases = ["uv_tool"]
        case "python", "python3": aliases = ["pip"]
        case "ruby", "rubygems": aliases = ["gem"]
        case "rust": aliases = ["cargo"]
        case "node", "nodejs": aliases = ["npm"]
        default: aliases = []
        }
        if !aliases.isEmpty { return aliases.filter(ids.contains) }
        let prefixes = ids.filter { $0.hasPrefix(query) }
        if !prefixes.isEmpty { return prefixes }
        let candidates = ids.filter { abs($0.count - query.count) <= 2 }
            .map { (id: $0, distance: editDistance(query, $0)) }
        guard let best = candidates.map(\.distance).min(), best <= 2 else { return [] }
        return candidates.filter { $0.distance == best }.map(\.id)
    }

    private static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        var previous = Array(0...rhs.count)
        for (i, left) in lhs.enumerated() {
            var row = [i + 1]
            for (j, right) in rhs.enumerated() {
                row.append(min(row[j] + 1, previous[j + 1] + 1, previous[j] + (left == right ? 0 : 1)))
            }
            previous = row
        }
        return previous[rhs.count]
    }
}
