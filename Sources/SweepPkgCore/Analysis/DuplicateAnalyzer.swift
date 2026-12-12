import Foundation

public enum PathHitStatus: String, Encodable, Sendable {
    case active, shadowed
    case notOnPath = "not_on_path"
}

public struct DuplicateRecommendation: Encodable, Equatable, Sendable {
    public enum Action: String, Encodable, Sendable {
        case keepAll = "keep_all"
        case deduplicate
    }

    public let action: Action
    public let keepInstanceId: String?
    public let removableInstanceIds: [String]
    public let reclaimableBytes: Int64
    public let reasons: [String]
    public let suggestedCommands: [String]
}

public struct DuplicateInstance: Encodable, Equatable, Sendable {
    public let provider: String
    public let environment: String?
    public let environmentLabel: String?
    public let name: String
    public let version: String
    public let installPath: String?
    public let instanceId: String?

    public fileprivate(set) var ownBytes: Int64?
    public fileprivate(set) var exclusiveBytes: Int64?
    public fileprivate(set) var inDegree: Int?
    public fileprivate(set) var installedOnRequest: Bool?
    public fileprivate(set) var pathHit: PathHitStatus?

    fileprivate var key: String {
        instanceId ?? Package.analysisKey(provider: provider, environment: environment, name: name, version: version)
    }

    fileprivate init(_ package: Package) {
        provider = package.providerID
        environment = package.environmentId
        environmentLabel = package.environmentLabel
        name = package.name
        version = package.version
        installPath = package.installPath
        instanceId = package.instanceId
    }

    fileprivate static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.provider != rhs.provider { return lhs.provider < rhs.provider }
        // Use the same package order as list and snapshot within a provider.
        return (lhs.name.lowercased(), lhs.version, lhs.name, lhs.environment ?? "", lhs.installPath ?? "", lhs.instanceId ?? "")
             < (rhs.name.lowercased(), rhs.version, rhs.name, rhs.environment ?? "", rhs.installPath ?? "", rhs.instanceId ?? "")
    }
}

public struct DuplicateGroup: Encodable, Equatable, Sendable {
    public enum Kind: String, Encodable, Sendable {
        case sameEcosystem = "same_ecosystem"
        case crossEcosystem = "cross_ecosystem"
    }

    public enum Reason: String, Encodable, Sendable {
        case crossEnvironment = "cross_environment"
        case multiVersion = "multi_version"
        case crossEcosystem = "cross_ecosystem"
    }

    public let kind: Kind
    public let reason: Reason
    public let normalizedName: String
    public let provider: String?
    public fileprivate(set) var instances: [DuplicateInstance]
    public fileprivate(set) var recommendation: DuplicateRecommendation? = nil
}

public enum DuplicateAnalyzer {
    public static func analyze(_ results: [PackageScanResult]) -> [DuplicateGroup] {
        let instances = results.flatMap(\.packages).map(DuplicateInstance.init)
        var groups = [DuplicateGroup]()
        for (provider, packages) in Dictionary(grouping: instances, by: \.provider) {
            let byName = Dictionary(grouping: packages) {
                provider == "pip" ? PackageNameNormalizer.pep503($0.name) : $0.name.lowercased()
            }
            for (name, matches) in byName where matches.count >= 2 {
                let environments = Set(matches.compactMap(\.environment))
                groups.append(DuplicateGroup(
                    kind: .sameEcosystem, reason: environments.count >= 2 ? .crossEnvironment : .multiVersion,
                    normalizedName: name, provider: provider, instances: matches.sorted(by: DuplicateInstance.precedes)
                ))
            }
        }

        let byName = Dictionary(grouping: instances) { PackageNameNormalizer.crossEcosystem($0.name) }
        for (name, matches) in byName where Set(matches.map(\.provider)).count >= 2 {
            groups.append(DuplicateGroup(
                kind: .crossEcosystem, reason: .crossEcosystem, normalizedName: name, provider: nil,
                instances: matches.sorted(by: DuplicateInstance.precedes)
            ))
        }

        return groups.sorted {
            if $0.kind != $1.kind { return $0.kind == .sameEcosystem }
            return ($0.normalizedName, $0.provider ?? "") < ($1.normalizedName, $1.provider ?? "")
        }
    }
}

public struct DuplicateSummary: Encodable, Equatable, Sendable {
    public let groupCount: Int
    public let sameEcosystemGroups: Int
    public let crossEcosystemGroups: Int
    public let instanceCount: Int

    private enum Identity: Hashable {
        case canonical(String)
        case untagged(provider: String, environment: String?, name: String, version: String, installPath: String?)
    }

    fileprivate init(groups: [DuplicateGroup]) {
        groupCount = groups.count
        sameEcosystemGroups = groups.filter { $0.kind == .sameEcosystem }.count
        crossEcosystemGroups = groupCount - sameEcosystemGroups
        var identities = Set<Identity>()
        for instance in groups.flatMap(\.instances) {
            identities.insert(instance.instanceId.map(Identity.canonical) ?? .untagged(
                provider: instance.provider, environment: instance.environment, name: instance.name,
                version: instance.version, installPath: instance.installPath
            ))
        }
        instanceCount = identities.count
    }
}

public struct DuplicatesDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "duplicates"
    public let generatedAt: String
    public let tool: ToolInfo
    public let summary: DuplicateSummary
    public let groups: [DuplicateGroup]
    public private(set) var warnings: [String]?

    public init(results: [PackageScanResult], generatedAt: String = SweepPkgJSON.timestamp(), tool: ToolInfo = ToolInfo()) {
        self.generatedAt = generatedAt
        self.tool = tool
        groups = DuplicateAnalyzer.analyze(results)
        summary = DuplicateSummary(groups: groups)
    }
}

extension DuplicatesDocument {
    public init(results: [PackageScanResult], graph: DependencyGraph, sizes: DiskUsageReport?,
                environment: [String: String] = ProcessInfo.processInfo.environment,
                warnings: [String] = []) {
        var warnings = warnings
        generatedAt = SweepPkgJSON.timestamp()
        tool = ToolInfo()
        var groups = DuplicateAnalyzer.analyze(results)
        var measures = [String: PackageSizeRecord]()
        for size in sizes?.packages ?? [] {
            let id = size.instanceId ?? Package.analysisKey(provider: size.provider, environment: size.environment,
                                                            name: size.name, version: size.version)
            measures[id] = size
        }
        let paths = groups.isEmpty ? [:] : LinkAnalyzer(environment: environment).pathIndex(warnings: &warnings)
        let pathIndex = DuplicatePathIndex(paths: paths, instances: groups.flatMap(\.instances), results: results)
        let isolated = Set(results.filter { $0.providerID == "pip" }.flatMap(\.environments)
            .filter { [.venv, .conda, .uv, .pyenv, .mise, .asdf, .homebrew, .system].contains($0.kind) }.map(\.id))
        for i in groups.indices {
            groups[i].instances = groups[i].instances.map { original in
                var instance = original
                let id = instance.key
                instance.ownBytes = measures[id]?.ownBytes
                instance.exclusiveBytes = measures[id]?.exclusiveBytes
                instance.inDegree = graph.directDependents(of: id).count
                instance.installedOnRequest = graph.node(id: id)?.installedOnRequest
                let env = results.first { $0.providerID == instance.provider }?.environments.first { $0.id == instance.environment }
                instance.pathHit = pathIndex.hit(for: instance, environment: env)
                return instance
            }
            groups[i].recommendation = groups[i].recommend(isolated: isolated)
        }
        self.warnings = warnings.isEmpty ? nil : warnings
        self.groups = groups
        summary = DuplicateSummary(groups: groups)
    }
}

private struct DuplicatePathIndex {
    // An executable under a versioned installation directory belongs to that instance,
    // including launchers whose command name differs from the package name.
    private var subtrees = [String: PathHitStatus]()
    private var executables = [String: PathHitStatus]()
    private var cargoBins = [String: [String: Set<String>]]()

    private let commands: Set<String>
    private var pipSites = [String: PipSite]()

    init(paths: [String: [PathExecutable]], instances: [DuplicateInstance], results: [PackageScanResult]) {
        commands = Set(paths.keys)
        let sites = instances.filter { $0.provider == "pip" }.compactMap(\.installPath)
        for site in Set(sites) where !paths.isEmpty { pipSites[site] = PipSite(site) }
        for matches in paths.values {
            for (index, hit) in matches.enumerated() {
                let status: PathHitStatus = index == 0 ? .active : .shadowed
                if executables[hit.realPath] != .active { executables[hit.realPath] = status }
                var path = hit.realPath[...]
                while let slash = path.lastIndex(of: "/") {
                    let key = String(path)
                    if subtrees[key] == .active { break }
                    subtrees[key] = status
                    path = path[..<slash]
                }
            }
        }
        for scan in results where scan.providerID == "cargo" && !paths.isEmpty {
            for root in scan.environments.compactMap(\.rootPath) { cargoBins[root] = CargoInstalls.bins(at: root) }
        }
    }

    func hit(for instance: DuplicateInstance, environment: EnvironmentScanResult?) -> PathHitStatus {
        // pip installs several distributions in one shared site-packages directory.
        if instance.provider == "pip", let site = instance.installPath.flatMap({ pipSites[$0] }),
           let launchers = site.launcherPaths(name: instance.name, version: instance.version, commands: commands) {
            let hits = launchers.compactMap { executables[$0] }
            if hits.contains(.active) { return .active }
            return hits.contains(.shadowed) ? .shadowed : .notOnPath
        }
        let tree = instance.provider == "pip" ? nil : instance.installPath.flatMap(canonicalPath).flatMap { subtrees[$0] }
        guard tree != .active, let root = environment?.rootPath,
              ["pip", "cargo", "gem"].contains(instance.provider) else { return tree ?? .notOnPath }
        let commands = instance.provider == "cargo" ? cargoBins[root]?["\(instance.name) \(instance.version)"] : nil
        var status = tree ?? .notOnPath
        for command in commands ?? [instance.name] where !command.contains("/") {
            if let path = canonicalPath(root + "/bin/" + command), let launcher = executables[path] {
                if launcher == .active { return .active }
                status = .shadowed
            }
        }
        return status
    }
}

private extension DuplicateInstance {
    func preferred(over other: Self) -> Bool {
        let rank = (pathHit == .active ? 1 : 0, (inDegree ?? 0) > 0 ? 1 : 0, installedOnRequest == true ? 1 : 0)
        let rhs = (other.pathHit == .active ? 1 : 0, (other.inDegree ?? 0) > 0 ? 1 : 0, other.installedOnRequest == true ? 1 : 0)
        if rank != rhs { return rank > rhs }
        return version.compare(other.version, options: .numeric) == .orderedDescending
    }
}

private extension DuplicateGroup {
    func recommend(isolated: Set<String>) -> DuplicateRecommendation {
        func isIsolated(_ instance: DuplicateInstance) -> Bool {
            instance.provider == "pip" && instance.environment.map(isolated.contains) == true
        }
        func isBootstrapPackage(_ instance: DuplicateInstance) -> Bool {
            let lowered = instance.name.lowercased()
            if instance.provider == "pip" { return ["pip", "setuptools", "wheel"].contains(lowered) }
            if instance.provider == "npm" { return ["npm", "corepack"].contains(lowered) }
            return false
        }
        if reason == .crossEnvironment && instances.allSatisfy(isIsolated)
            && Set(instances.compactMap(\.environment)).count == instances.count {
            return .init(action: .keepAll, keepInstanceId: nil, removableInstanceIds: [], reclaimableBytes: 0,
                         reasons: ["Each installation belongs to a separate isolated Python environment."], suggestedCommands: [])
        }
        let keep = instances.sorted { $0.preferred(over: $1) }[0]
        let removable = instances.filter {
            $0.key != keep.key && ($0.inDegree ?? 0) == 0 && !isIsolated($0) && !isBootstrapPackage($0)
        }
        var reasons = ["Keep \(keep.key) (PATH: \(keep.pathHit?.rawValue ?? "unknown"), dependents: \(keep.inDegree ?? 0), explicitly installed: \(keep.installedOnRequest.map(String.init) ?? "unknown"), version: \(keep.version))."]
        if instances.contains(where: isIsolated) { reasons.append("Preserve packages in isolated Python environments.") }
        if instances.contains(where: isBootstrapPackage) { reasons.append("Preserve core package-manager bootstrap packages.") }
        reasons.append(removable.isEmpty ? "No other instance qualifies for removal." : "Removal candidates have no known dependents.")
        return .init(action: removable.isEmpty ? .keepAll : .deduplicate, keepInstanceId: keep.key,
                     removableInstanceIds: removable.map(\.key),
                     reclaimableBytes: removable.reduce(0) { $0 + ($1.exclusiveBytes ?? $1.ownBytes ?? 0) },
                     reasons: reasons, suggestedCommands: removable.map {
                         "sweep-pkg ops uninstall " + shellArgument($0.name) + " --instance-id " + shellArgument($0.key)
                     })
    }

    func shellArgument(_ value: String) -> String {
        if !value.isEmpty && value.utf8.allSatisfy({ byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || "-._/:@+".utf8.contains(byte)
        }) { return value }
        return shellQuote(value)
    }
}
