import Foundation

public enum PackageNameNormalizer {
    public static func pep503(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "[-_.]+", with: "-", options: .regularExpression)
    }

    public static func crossEcosystem(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "[-_]+", with: "-", options: .regularExpression)
    }
}

struct PackageNameQuery {
    let lowercase: String
    let normalized: String

    init(_ query: String) {
        lowercase = query.lowercased()
        normalized = PackageNameNormalizer.pep503(query)
    }

    func matches(_ name: String, provider: String) -> Bool {
        provider == "pip" ? PackageNameNormalizer.pep503(name) == normalized : name.lowercased() == lowercase
    }
}

public struct PackageDependencyInfo: Sendable, Equatable {
    public let directDependencies: [String]
    public let installedOnRequest: Bool?

    public init(directDependencies: [String], installedOnRequest: Bool? = nil) {
        self.directDependencies = Set(directDependencies).sorted()
        self.installedOnRequest = installedOnRequest
    }
}

public struct DependencyCollectionResult: Sendable, Equatable {
    public let byInstanceId: [String: PackageDependencyInfo]
    public let warnings: [String]

    public init(byInstanceId: [String: PackageDependencyInfo], warnings: [String] = []) {
        self.byInstanceId = byInstanceId
        self.warnings = warnings
    }
}

extension Package {
    public var analysisKey: String {
        instanceId ?? Self.analysisKey(provider: providerID, environment: environmentId, name: name, version: version)
    }

    static func analysisKey(provider: String, environment: String?, name: String, version: String) -> String {
        "\(provider)::\(environment ?? "")::\(name)::\(version)"
    }
}
