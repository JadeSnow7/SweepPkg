import Foundation

public struct GemProvider: PackageProvider {
    public let id = "gem"
    public let displayName = "Ruby Gems"
    public let iconName = "diamond.fill"
    private let command: ProviderCommand

    public init(
        runner: any CommandRunning = ProcessRunner(config: .packageFinder),
        toolFinder: @escaping @Sendable (String) -> URL? = ToolLocator.find
    ) {
        command = ProviderCommand(tool: "gem", runner: runner, toolFinder: toolFinder)
    }

    public var executablePath: String? { command.executablePath }

    public func scan() async -> PackageScanResult {
        await command.scan(
            id: id, displayName: displayName, arguments: ["list", "--local"],
            requiresZeroExit: true, rootArguments: ["env", "gemdir"], relativePath: Self.relativePath,
            parse: Self.parse
        )
    }

    private static func relativePath(_ entry: ParsedPackageList.Entry, in root: URL) -> String? {
        let stem = "\(entry.name)-\(entry.version)"
        let directory = "gems/\(stem)"
        if !entry.isDefaultGem || FileManager.default.fileExists(atPath: root.appendingPathComponent(directory).path) {
            return directory
        }
        let spec = "specifications/default/\(stem).gemspec"
        return FileManager.default.fileExists(atPath: root.appendingPathComponent(spec).path) ? spec : nil
    }

    private static func parse(_ result: CommandResult) -> ParsedPackageList? {
        result.parseLines { raw, list in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line == "*** LOCAL GEMS ***" { return }
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard fields.count == 2, fields[1].first == "(", fields[1].last == ")" else {
                list.skipped += 1
                return
            }
            let versions = fields[1].dropFirst().dropLast()
            guard !versions.contains("("), !versions.contains(")") else {
                list.skipped += 1
                return
            }
            for item in versions.components(separatedBy: ",") {
                var value = item.trimmingCharacters(in: .whitespaces)[...]
                let isDefault = value.hasPrefix("default:")
                if isDefault { value = value.dropFirst("default:".count) }
                guard let version = value.split(maxSplits: 1, whereSeparator: \.isWhitespace).first else {
                    list.skipped += 1
                    continue
                }
                list.entries.append(.init(name: String(fields[0]), version: String(version), isDefaultGem: isDefault))
            }
        }
    }
}
