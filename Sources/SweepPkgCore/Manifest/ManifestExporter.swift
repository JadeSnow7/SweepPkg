import Foundation

extension EnvironmentScanResult {
    // Keep the last component of interpreter symlinks: two virtual environments may share the same binary.
    func matchesManifestPath(_ absolutePath: String) -> Bool {
        let path = entryPath(absolutePath)
        if entryPath(executablePath) == path { return true }
        guard let rootPath else { return false }
        return (canonicalPath(rootPath) ?? rootPath) == (canonicalPath(absolutePath) ?? path)
    }
}

public enum ManifestExporter {
    public static func export(results: [PackageScanResult], metadata: DependencyCollectionResult,
                              registeredEntries: [RegistryEntry], includeAll: Bool = false,
                              homeDir: String = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()) -> ManifestDocument {
        let paths = PathNormalizer(homeDir: homeDir)
        let graph = DependencyGraph(results: results, metadata: metadata)
        var warnings = Set(metadata.warnings)
        var packages = [ManifestPackage]()
        for scan in results {
            if let warning = scan.warning { warnings.insert("\(scan.providerID): \(warning)") }
            if case let .failed(reason) = scan.status { warnings.insert("\(scan.providerID): \(reason)") }
            let kind: RegistryKind? = scan.providerID == "pip" ? .python : scan.providerID == "npm" ? .node : nil
            let entries = registeredEntries.filter { $0.kind == kind }
            for env in scan.environments {
                if !env.isComplete, let warning = env.warning { warnings.insert("\(scan.providerID): \(warning)") }
            }
            let registrations = scan.environments.compactMap { env -> (String, RegistryEntry)? in
                entries.first(where: { env.matchesManifestPath($0.path) }).map { (env.id, $0) }
            }
            let registered = Dictionary(registrations, uniquingKeysWith: { first, _ in first })
            for package in scan.packages {
                let env = scan.environments.first { $0.id == package.environmentId }
                let registration = env.flatMap { registered[$0.id] }
                if !includeAll {
                    let topLevel = graph.directDependents(of: package.analysisKey).isEmpty
                    switch scan.providerID {
                    case "homebrew_formula":
                        if let requested = metadata.byInstanceId[package.analysisKey]?.installedOnRequest {
                            guard requested else { continue }
                        } else {
                            warnings.insert("Homebrew install-request metadata unavailable. Selecting formulae without installed dependents.")
                            guard topLevel else { continue }
                        }
                    case "pip":
                        guard registration != nil, topLevel, !["pip", "setuptools", "wheel"].contains(package.name.lowercased()) else { continue }
                    case "npm":
                        guard !["npm", "corepack"].contains(package.name.lowercased()) else { continue }
                    case "gem":
                        guard topLevel, !package.isDefaultGem, let path = package.installPath, !path.contains("/specifications/default/") else { continue }
                    default: break
                    }
                }
                // For an unregistered interpreter, the executable distinguishes versions sharing one install prefix.
                let bindEnvironment = kind == .python || (kind == .node && scan.environments.count > 1)
                let path = registration?.path ?? (bindEnvironment ? env?.executablePath : nil)
                packages.append(.init(provider: scan.providerID, name: package.name, version: package.version,
                                      environmentPath: path.map(paths.manifestPath),
                                      environmentLabel: registration?.label ?? (path == nil ? nil : env?.label)))
            }
        }
        let environments = registeredEntries.map {
            ManifestEnvironment(id: $0.id, kind: $0.kind, path: paths.manifestPath($0.path), label: $0.label)
        }
        // Provider diagnostics may also include paths to metadata under the source user's home.
        let prefix = paths.homeDir + "/"
        let portableWarnings = warnings.map { $0.replacingOccurrences(of: prefix, with: "~/") }.sorted()
        return ManifestDocument(selectionMode: includeAll ? .all : .explicit, environments: environments,
                                packages: packages, warnings: portableWarnings)
    }
}
