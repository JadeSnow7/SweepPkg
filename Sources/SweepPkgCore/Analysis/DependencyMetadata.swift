import Foundation

public enum PackageNameNormalizer {
    public static func pep503(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "[-_.]+", with: "-", options: .regularExpression)
    }

    public static func crossEcosystem(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "[-_]+", with: "-", options: .regularExpression)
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
        instanceId ?? "\(providerID)::\(environmentId ?? "")::\(name)::\(version)"
    }
}
