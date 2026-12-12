import Foundation

public struct OperationInputError: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

public enum PackageOperation: String, Sendable {
    case install, upgrade, uninstall, autoremove
}

private enum NativeProvider: String {
    case formula = "homebrew_formula", cask = "homebrew_cask", pip, npm, cargo, uv = "uv_tool", gem

    func arguments(_ action: PackageOperation, name: String, version: String?) -> [String] {
        let verb = action.rawValue
        switch self {
        case .formula: return action == .autoremove ? [verb] : [verb, name]
        case .cask: return [verb, "--cask", name]
        case .pip:
            if action == .upgrade { return ["-m", "pip", "install", "--upgrade", name] }
            if action == .uninstall { return ["-m", "pip", verb, "-y", name] }
            return ["-m", "pip", verb, name + (version.map { "==" + $0 } ?? "")]
        case .npm:
            return [action == .upgrade ? "update" : verb, "-g", name + (version.map { "@" + $0 } ?? "")]
        case .cargo:
            return [action == .upgrade ? "install" : verb, name] + (version.map { ["--version", $0] } ?? [])
        case .uv: return ["tool", verb, name + (version.map { "==" + $0 } ?? "")]
        case .gem:
            let args = action == .uninstall ? [verb, "-x", name] : [action == .upgrade ? "update" : verb, name]
            return args + (version.map { ["-v", $0] } ?? [])
        }
    }
}

private struct OperationGuard {
    let graph: DependencyGraph
    let results: [PackageScanResult]

    func affectedEnvironments(for ids: Set<String>) -> [String] {
        let links = RuntimeClusterLinks.resolve(results: results, nodes: graph.nodes)
        return results.flatMap { result in
            result.environments.compactMap { env -> String? in
                guard let node = links[GraphCluster.id(result.providerID, env.id)], ids.contains(node) else { return nil }
                return env.id
            }
        }.sorted()
    }

    func removal(_ node: DependencyNode) -> (reasons: [String], dependents: [String], environments: [String]) {
        let dependents = graph.removalImpact(of: node.id)!.transitiveDependents.map(\.id)
        let envs = node.providerID == "homebrew_formula" ? affectedEnvironments(for: [node.id]) : []
        var reasons = [String]()
        if !dependents.isEmpty { reasons.append("Other installed packages depend on this instance.") }
        if !envs.isEmpty { reasons.append("This formula supplies a runtime to the listed environments.") }
        return (reasons, dependents, envs)
    }
}

public struct PackageOperator: Sendable {
    private let results: [PackageScanResult]
    private let graph: DependencyGraph
    private let warnings: [String]

    public init(results: [PackageScanResult], metadata: DependencyCollectionResult) {
        self.results = results
        graph = DependencyGraph(results: results, metadata: metadata)
        warnings = metadata.warnings + results.compactMap { scan in
            if case let .failed(detail) = scan.status { return "\(scan.providerID): \(detail)" }
            return scan.warning.map { "\(scan.providerID): \($0)" }
        }
    }

    private static func validate(_ token: String, field: String) throws {
        guard !token.isEmpty, !token.hasPrefix("-"),
              token.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            throw OperationInputError("Invalid \(field). Use a nonempty value without a leading dash, whitespace, or control characters.")
        }
    }

    public static func validate(_ action: PackageOperation, name: String?, provider: String?, version: String?) throws {
        if action != .autoremove { try Self.validate(name ?? "", field: "package name") }
        if let version { try Self.validate(version, field: "version") }
        if let provider, NativeProvider(rawValue: provider) == nil { throw OperationInputError("Unknown provider '\(provider)'.") }
        if action == .install && provider == nil { throw OperationInputError("Install requires --provider.") }
    }

    public func plan(_ action: PackageOperation, name: String? = nil, provider: String? = nil,
                     env: String? = nil, version: String? = nil, instanceId: String? = nil) async throws -> OperationPlanDocument {
        try Self.validate(action, name: name, provider: provider, version: version)
        if action == .autoremove { return await autoremove(provider: provider ?? NativeProvider.formula.rawValue) }

        let name = name!
        let command = "ops " + action.rawValue
        func blocked(_ reasons: [String]) -> OperationPlanDocument {
            .init(command: command, steps: [.init(action: action.rawValue, target: name, provider: provider,
                                                  environmentId: env, safety: .blocked, reasons: reasons)], warnings: warnings)
        }
        let scans = results.filter { provider == nil || provider == $0.providerID }
        let selectorPath = env.flatMap { $0.hasPrefix("/") ? entryPath($0) : nil }
        func matchesEnv(_ candidate: EnvironmentScanResult) -> Bool {
            if env == nil || candidate.id == env { return true }
            guard let selectorPath else { return false }
            return candidate.rootPath.map(entryPath) == selectorPath || entryPath(candidate.executablePath) == selectorPath
        }
        let scan: PackageScanResult
        let selectedEnv: EnvironmentScanResult?
        var target: Package?
        if action == .install {
            guard let found = scans.first else { return blocked(["Provider is unavailable."]) }
            scan = found
            let candidates = scan.environments.filter(matchesEnv)
            let active = candidates.filter(\.isActive)
            if candidates.count == 1 { selectedEnv = candidates[0] }
            else if env == nil && active.count == 1 { selectedEnv = active[0] }
            else if !scan.environments.isEmpty || env != nil {
                return blocked(["Select one environment with --env."] + (candidates.isEmpty ? scan.environments : candidates).map {
                    "\($0.id)  \($0.executablePath)"
                })
            } else { selectedEnv = nil }
        } else {
            let query = PackageNameQuery(name)
            let candidates = scans.flatMap { source in
                source.packages.filter { package in
                    guard query.matches(package.name, provider: source.providerID),
                          instanceId == nil || package.analysisKey == instanceId else { return false }
                    if env == nil || env == package.environmentId { return true }
                    return source.environments.contains { $0.id == package.environmentId && matchesEnv($0) }
                }
            }
            guard candidates.count == 1 else {
                let reason = candidates.isEmpty ? "No matching installed instance." : "Multiple matching instances. Select a provider, environment or instance ID."
                return blocked([reason] + candidates.map {
                    "provider=\($0.providerID) environmentId=\($0.environmentId ?? "-") version=\($0.version) instanceId=\($0.analysisKey)"
                }.sorted())
            }
            let package = candidates[0]
            target = package
            scan = scans.first { $0.providerID == package.providerID }!
            selectedEnv = scan.environments.first { $0.id == package.environmentId }
            // A name-only native command must not act on siblings of the selected version.
            let siblings = scan.packages.filter { $0.environmentId == package.environmentId && query.matches($0.name, provider: $0.providerID) }
            if siblings.count > 1 && !(action == .uninstall && package.providerID == "gem") {
                return blocked(["The native \(package.providerID) command cannot select a single installed version of \(name)."])
            }
        }
        guard let native = NativeProvider(rawValue: scan.providerID) else { throw OperationInputError("Unsupported provider '\(scan.providerID)'.") }
        guard let exe = selectedEnv?.executablePath ?? scan.executablePath, exe.hasPrefix("/"), !exe.utf8.contains(0) else {
            return blocked(["No absolute executable path was discovered for the selected provider."])
        }
        let packageName = target?.name ?? name
        try Self.validate(packageName, field: "installed package name")
        var pin = action == .install ? version : nil
        if native == .gem && action == .uninstall {
            pin = target?.version
            if let pin { try Self.validate(pin, field: "installed gem version") }
        }
        var notes = warnings
        if pin != nil && (native == .formula || native == .cask) {
            notes.append("Homebrew installs the named formula or cask without an arbitrary version pin.")
        }
        var reasons = [String](), dependents = [String](), environments = [String]()
        if action == .uninstall, let target, let node = graph.node(id: target.analysisKey) {
            (reasons, dependents, environments) = OperationGuard(graph: graph, results: results).removal(node)
            if !scan.isComplete || warnings.contains(where: { $0.hasPrefix(scan.providerID + ":") }) {
                reasons.append("Dependency or inventory information is incomplete for this provider.")
            }
        }
        let step = OperationStep(action: action.rawValue, target: packageName, provider: scan.providerID,
                                 environmentId: selectedEnv?.id ?? target?.environmentId, executable: exe,
                                 arguments: native.arguments(action, name: packageName, version: pin),
                                 safety: reasons.isEmpty ? .safe : .blocked, reasons: reasons,
                                 affectedDependents: dependents.isEmpty ? nil : dependents,
                                 affectedEnvironments: environments.isEmpty ? nil : environments)
        return .init(command: command, steps: [step], warnings: notes)
    }

    private func autoremove(provider: String) async -> OperationPlanDocument {
        let command = "ops autoremove"
        guard provider == NativeProvider.formula.rawValue else {
            return .init(command: command, steps: [], warnings: ["Autoremove is unsupported for \(provider)."])
        }
        let formulae = graph.nodes.filter { $0.providerID == provider }
        guard let scan = results.first(where: { $0.providerID == provider }),
              let brew = scan.executablePath, brew.hasPrefix("/"), !brew.utf8.contains(0),
              scan.status == .ok, scan.isComplete, formulae.allSatisfy({ $0.installedOnRequest != nil }) else {
            return .init(command: command, steps: [.init(action: "autoremove", target: provider, provider: provider,
                          safety: .blocked, reasons: ["A complete Homebrew inventory and install-request metadata are required to identify orphans."])],
                         warnings: warnings)
        }
        let orphans = formulae.filter { $0.installedOnRequest == false && graph.directDependents(of: $0.id).isEmpty }
        guard !orphans.isEmpty else { return .init(command: command, steps: [], warnings: warnings + ["No Homebrew formula orphans found."]) }
        // brew can also prune dependency-only formulae once their last orphan parent is removed.
        var removed = Set(orphans.map(\.id))
        var pending = orphans
        while let node = pending.popLast() {
            for child in graph.directDependencies(of: node.id) where child.installedOnRequest == false && !removed.contains(child.id) {
                if graph.directDependents(of: child.id).allSatisfy({ removed.contains($0.id) }) {
                    removed.insert(child.id)
                    pending.append(child)
                }
            }
        }
        let environments = OperationGuard(graph: graph, results: results).affectedEnvironments(for: removed)
        let sizes = await DiskUsageAnalyzer.analyze(results: [scan], graph: graph)
        let bytes = sizes.packages.reduce(Int64(0)) { total, size in
            let key = size.instanceId ?? Package.analysisKey(provider: provider, environment: size.environment, name: size.name, version: size.version)
            return total + (removed.contains(key) ? size.ownBytes ?? 0 : 0)
        }
        var reasons = ["Orphan formulae: " + orphans.map(\.name).sorted().joined(separator: ", ")]
        if !environments.isEmpty { reasons.append("Autoremove would remove a runtime used by the listed environments.") }
        let step = OperationStep(action: "autoremove", target: provider, provider: provider, executable: brew,
                                 arguments: ["autoremove"], safety: environments.isEmpty ? .safe : .blocked,
                                 reasons: reasons, affectedEnvironments: environments.isEmpty ? nil : environments)
        return .init(command: command, steps: [step], warnings: warnings, estimatedReclaimBytes: bytes)
    }
}
