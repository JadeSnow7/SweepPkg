import Foundation

public enum EnvironmentKind: String, Codable, Hashable, Sendable {
    case system, homebrew, venv, pyenv, uv, conda, mise, asdf, nvm, fnm, volta, custom, `default`
}

public struct ScanOptions: Sendable, Equatable {
    public let includeMultipleEnvironments: Bool
    public let extraEnvironmentPaths: [String]
    public let onlyExplicitEnvironments: Bool
    public let workingDirectory: String

    public init(
        includeMultipleEnvironments: Bool = true, extraEnvironmentPaths: [String] = [],
        onlyExplicitEnvironments: Bool = false, workingDirectory: String = FileManager.default.currentDirectoryPath
    ) {
        self.includeMultipleEnvironments = includeMultipleEnvironments
        self.extraEnvironmentPaths = extraEnvironmentPaths
        self.onlyExplicitEnvironments = onlyExplicitEnvironments
        self.workingDirectory = workingDirectory
    }
}

public struct EnvironmentScanResult: Sendable, Equatable {
    public let id: String
    public let label: String
    public let kind: EnvironmentKind
    public let executablePath: String
    public let rootPath: String?
    public let isActive: Bool
    public let status: PackageScanResult.Status
    public let packages: [Package]
    public let scanDuration: TimeInterval
    public let warning: String?
    public let isComplete: Bool

    public init(
        id: String, label: String, kind: EnvironmentKind, executablePath: String, rootPath: String? = nil,
        status: PackageScanResult.Status, packages: [Package] = [], scanDuration: TimeInterval = 0,
        warning: String? = nil, isComplete: Bool = true, isActive: Bool = false
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.executablePath = executablePath
        self.rootPath = rootPath
        self.isActive = isActive
        self.status = status
        self.packages = packages
        self.scanDuration = scanDuration
        self.warning = warning
        self.isComplete = isComplete
    }
}
