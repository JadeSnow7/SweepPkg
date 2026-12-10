import Foundation

public struct PipProvider: PackageProvider {
    public let id = "pip"
    public let displayName = "pip (Python)"
    public let iconName = "cube.box.fill"
    private let command: ProviderCommand

    public init(
        runner: any CommandRunning = ProcessRunner(config: .packageFinder),
        toolFinder: @escaping @Sendable (String) -> URL? = ToolLocator.find
    ) {
        command = ProviderCommand(tool: "python3", runner: runner, toolFinder: toolFinder)
    }

    public var executablePath: String? { command.executablePath }

    public func scan() async -> PackageScanResult {
        await command.scan(
            id: id, displayName: displayName, arguments: ["-m", "pip", "list", "--format=json"],
            requiresZeroExit: true, parse: Self.parse
        )
    }

    private static func parse(_ result: CommandResult) -> ParsedPackageList? {
        var list = ParsedPackageList()
        if result.stdout.allSatisfy({ [0x20, 0x09, 0x0D, 0x0A].contains($0) }) { return list }
        guard let entries = result.jsonOutput as? [Any] else { return nil }
        for entry in entries {
            guard let fields = entry as? [String: Any],
                let name = fields["name"] as? String, let version = fields["version"] as? String
            else {
                list.skipped += 1
                continue
            }
            list.entries.append((name, version))
        }
        return list
    }
}
