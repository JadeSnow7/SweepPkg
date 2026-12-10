public actor PackageScanner {
    public static let shared = PackageScanner()

    private let providers: [any PackageProvider]

    public init(providers: [any PackageProvider]? = nil) {
        self.providers = providers ?? [
            HomebrewFormulaProvider(), HomebrewCaskProvider(), NpmProvider(), PipProvider(), GemProvider(),
            CargoProvider(), UvToolProvider(),
        ]
    }

    public func providersSnapshot() -> [any PackageProvider] {
        providers
    }

    public func availableProviderIDs() -> [String] {
        providers.map(\.id)
    }

    public func scan(providerID: String) async -> PackageScanResult? {
        await scan(providerID: providerID, options: ScanOptions())
    }

    public func scan(providerID: String, options: ScanOptions) async -> PackageScanResult? {
        await providers.first { $0.id == providerID }?.scan(options: options)
    }

    public func scanAll() async -> [PackageScanResult] {
        await scanAll(options: ScanOptions())
    }

    public func scanAll(options: ScanOptions) async -> [PackageScanResult] {
        await scan(providers, options: options)
    }

    public func scan(providerIDs: [String]) async -> [PackageScanResult] {
        await scan(providerIDs: providerIDs, options: ScanOptions())
    }

    public func scan(providerIDs: [String], options: ScanOptions) async -> [PackageScanResult] {
        let selected = Set(providerIDs)
        return await scan(providers.filter { selected.contains($0.id) }, options: options)
    }

    private func scan(_ selected: [any PackageProvider], options: ScanOptions) async -> [PackageScanResult] {
        await withTaskGroup(of: (Int, PackageScanResult).self) { group in
            for (index, provider) in selected.enumerated() {
                group.addTask { (index, await provider.scan(options: options)) }
            }
            var results = [(Int, PackageScanResult)]()
            for await result in group {
                results.append(result)
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}
