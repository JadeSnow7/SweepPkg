public struct DuplicateInstance: Encodable, Equatable, Sendable {
    public let provider: String
    public let environment: String?
    public let environmentLabel: String?
    public let name: String
    public let version: String
    public let installPath: String?
    public let instanceId: String?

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
    public let instances: [DuplicateInstance]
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

    public init(results: [PackageScanResult], generatedAt: String = SweepPkgJSON.timestamp(), tool: ToolInfo = ToolInfo()) {
        self.generatedAt = generatedAt
        self.tool = tool
        groups = DuplicateAnalyzer.analyze(results)
        summary = DuplicateSummary(groups: groups)
    }
}
