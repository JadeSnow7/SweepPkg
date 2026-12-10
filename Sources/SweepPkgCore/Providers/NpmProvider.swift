import Foundation

public struct NpmProvider: PackageProvider {
    public let id = "npm"
    public let displayName = "npm Global"
    public let iconName = "shippingbox.fill"
    private let command: ProviderCommand

    public init(
        runner: any CommandRunning = ProcessRunner(config: .packageFinder),
        discoverer: any EnvironmentDiscovering = NodeEnvironmentDiscoverer()
    ) {
        command = ProviderCommand(tool: "npm", runner: runner, discoverer: discoverer)
    }

    public init(
        runner: any CommandRunning = ProcessRunner(config: .packageFinder),
        toolFinder: @escaping @Sendable (String) -> URL?
    ) {
        command = ProviderCommand(tool: "npm", runner: runner, toolFinder: toolFinder)
    }

    public var executablePath: String? { command.executablePath }

    public func scan() async -> PackageScanResult {
        await scan(options: ScanOptions())
    }

    public func scan(options: ScanOptions) async -> PackageScanResult {
        await command.scan(
            options: options, id: id, displayName: displayName, arguments: ["ls", "-g", "--depth=0", "--json"],
            rootArguments: ["root", "-g"], parse: Self.parse
        )
    }

    private static func parse(_ result: CommandResult) -> ParsedPackageList? {
        guard let object = result.jsonOutput as? [String: Any] else { return nil }
        var list = ParsedPackageList()
        guard let dependencies = object["dependencies"] else { return list }
        guard let packages = dependencies as? [String: Any] else { return nil }
        for (name, value) in packages {
            guard let fields = value as? [String: Any], let version = fields["version"] as? String,
                !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                list.skipped += 1
                continue
            }
            list.entries.append(.init(name: name, version: version))
        }
        return list
    }
}
