import Foundation

public enum ManifestPlanner {
    private struct Target: Hashable {
        let provider: String
        let path: String?
    }

    private struct LocalTarget {
        let environmentID: String?
        let missingEnvironment: Bool
        let blockedReason: String?

        init(target: Target, scan: PackageScanResult?, paths: PathNormalizer) {
            guard let portable = target.path else {
                let environments = scan?.environments ?? []
                let active = environments.filter(\.isActive)
                environmentID = environments.count == 1 ? environments[0].id : active.count == 1 ? active[0].id : nil
                missingEnvironment = false
                blockedReason = nil
                return
            }
            let path = paths.expandManifestPath(portable)
            let kind: RegistryKind? = target.provider == "pip" ? .python : target.provider == "npm" ? .node : nil
            if let kind {
                missingEnvironment = RegistryEntry(id: "", kind: kind, path: path, label: "", addedAt: "").invalidReason != nil
            } else {
                missingEnvironment = !FileManager.default.fileExists(atPath: path)
            }
            // A path in an imported file may identify a local scan, but cannot introduce an executable.
            let matches = scan?.environments.filter { $0.matchesManifestPath(path) } ?? []
            environmentID = matches.count == 1 ? matches[0].id : nil
            if missingEnvironment {
                blockedReason = "Environment \(portable) is missing or invalid on this machine. Restore it before syncing."
            } else if environmentID == nil {
                blockedReason = "Environment \(portable) has no unique match in the local scan. Register the intended environment with 'env add'."
            } else {
                blockedReason = nil
            }
        }
    }

    public static func check(_ document: ManifestDocument, file: String, results: [PackageScanResult],
                             providers: [String] = [], upgradeMismatch: Bool = false, pinVersions: Bool = false,
                             homeDir: String = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()) async throws -> ManifestCheckDocument {
        let paths = PathNormalizer(homeDir: homeDir)
        let selected = Set(providers)
        let environments = document.environments.compactMap { env -> ManifestEnvironmentCheck? in
            if !selected.isEmpty && env.kind != .workspace && !selected.contains(env.kind == .python ? "pip" : "npm") { return nil }
            let reason = env.invalidReason(using: paths)
            return .init(path: env.path, kind: env.kind, label: env.label, status: reason == nil ? .present : .missing, reason: reason)
        }
        let packages = document.packages.filter { selected.isEmpty || selected.contains($0.provider) }.sorted(by: ManifestPackage.ordered)
        let targets = Set(packages.map { Target(provider: $0.provider, path: $0.environmentPath) })
        let locals = Dictionary(uniqueKeysWithValues: targets.map { target in
            (target, LocalTarget(target: target, scan: results.first { $0.providerID == target.provider }, paths: paths))
        })
        func lookupName(_ name: String, _ provider: String) -> String {
            provider == "pip" ? PackageNameNormalizer.pep503(name) : name.lowercased()
        }
        let inventory = results.map { scan in
            (scan.providerID, Dictionary(grouping: scan.packages) { lookupName($0.name, scan.providerID) })
        }
        let installed = Dictionary(uniqueKeysWithValues: inventory)
        var missingEnvironments = Set(environments.filter { $0.status == .missing }.map(\.path))
        let native = PackageOperator(results: results, metadata: .init(byInstanceId: [:]))
        var steps = [OperationStep]()
        var items = [ManifestItemCheck]()
        var warnings = Set(document.warnings)
        for scan in results {
            if let warning = scan.warning { warnings.insert("\(scan.providerID): \(warning)") }
            if case let .failed(reason) = scan.status { warnings.insert("\(scan.providerID): \(reason)") }
        }
        for package in packages {
            let local = locals[Target(provider: package.provider, path: package.environmentPath)]!
            let candidates = installed[package.provider]?[lookupName(package.name, package.provider)] ?? []
            let matched = candidates.filter { local.environmentID == nil || $0.environmentId == local.environmentID }
            let versions = local.blockedReason == nil ? Set(matched.map(\.version)).sorted() : []
            let status: ManifestItemCheck.Status
            if local.missingEnvironment, let path = package.environmentPath {
                missingEnvironments.insert(path)
                status = .missingEnvironment
            } else if versions.contains(package.version) { status = .satisfied }
            else if versions.isEmpty { status = .missing }
            else { status = .versionMismatch }
            items.append(.init(provider: package.provider, name: package.name, version: package.version,
                               environmentPath: package.environmentPath, installedVersions: versions, status: status))
            guard status != .satisfied, status != .versionMismatch || upgradeMismatch else { continue }
            let action: PackageOperation = status == .versionMismatch ? .upgrade : .install
            if let reason = local.blockedReason {
                steps.append(.init(action: action.rawValue, target: package.name, provider: package.provider,
                                   safety: .blocked, reasons: [reason], affectedEnvironments: package.environmentPath.map { [$0] }))
                continue
            }
            let canPin = ["pip", "npm", "cargo", "gem"].contains(package.provider)
            if pinVersions && !canPin {
                let provider = package.provider.hasPrefix("homebrew_") ? "Homebrew" : package.provider
                warnings.insert("\(provider) manifest sync does not pin arbitrary versions.")
            }
            let version = pinVersions && canPin && action == .install ? package.version : nil
            let plan = try await native.plan(action, name: package.name, provider: package.provider, env: local.environmentID, version: version)
            steps += plan.steps
            warnings.formUnion(plan.warnings)
        }
        let plan = OperationPlanDocument(command: "manifest sync", steps: steps, warnings: warnings.sorted())
        let summary = ManifestCheckDocument.Summary(satisfied: items.filter { $0.status == .satisfied }.count,
                                                    missing: items.filter { $0.status == .missing }.count,
                                                    versionMismatch: items.filter { $0.status == .versionMismatch }.count,
                                                    missingEnvironments: missingEnvironments.count)
        return .init(manifestFile: file, summary: summary, environments: environments, items: items, plan: plan, warnings: plan.warnings)
    }
}
