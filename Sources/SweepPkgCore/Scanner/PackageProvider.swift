public protocol PackageProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    var iconName: String { get }
    var executablePath: String? { get }
    func scan() async -> PackageScanResult
}

extension PackageProvider {
    public var executablePath: String? { nil }
}
