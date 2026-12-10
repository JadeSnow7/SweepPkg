import Foundation

public struct PackageScanResult: Sendable {
    public enum Status: Sendable, Equatable {
        case ok
        case notInstalled
        case failed(String)
    }

    public let providerID: String
    public let displayName: String
    public let status: Status
    public let packages: [Package]
    public let scanDuration: TimeInterval
    public let warning: String?
    public let isComplete: Bool
    public let executablePath: String?
    public let environments: [EnvironmentScanResult]

    public init(
        providerID: String, displayName: String, status: Status,
        packages: [Package] = [], scanDuration: TimeInterval = 0,
        warning: String? = nil, isComplete: Bool = true, executablePath: String? = nil,
        environments: [EnvironmentScanResult] = []
    ) {
        self.providerID = providerID
        self.displayName = displayName
        self.status = status
        self.packages = packages
        self.scanDuration = scanDuration
        self.warning = warning
        self.isComplete = isComplete
        self.executablePath = executablePath
        self.environments = environments
    }

    public static func notInstalled(providerID: String, displayName: String) -> Self {
        Self(providerID: providerID, displayName: displayName, status: .notInstalled)
    }

    public static func failed(
        providerID: String, displayName: String, error: String,
        scanDuration: TimeInterval = 0, executablePath: String? = nil
    ) -> Self {
        Self(
            providerID: providerID, displayName: displayName, status: .failed(error),
            scanDuration: scanDuration, isComplete: false, executablePath: executablePath
        )
    }
}
