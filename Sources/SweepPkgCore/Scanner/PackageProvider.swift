public protocol PackageProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    var iconName: String { get }
    var executablePath: String? { get }
    func scan() async -> PackageScanResult
    func scan(options: ScanOptions) async -> PackageScanResult
}

extension PackageProvider {
    public var executablePath: String? { nil }

    public func scan(options: ScanOptions) async -> PackageScanResult {
        await scan()
    }
}
