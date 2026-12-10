import Foundation

public struct UvToolProvider: PackageProvider {
    public let id = "uv_tool"
    public let displayName = "uv Tools"
    public let iconName = "bolt.fill"
    private let command: ProviderCommand

    public init(
        runner: any CommandRunning = ProcessRunner(config: .packageFinder),
        toolFinder: @escaping @Sendable (String) -> URL? = ToolLocator.find
    ) {
        command = ProviderCommand(tool: "uv", runner: runner, toolFinder: toolFinder)
    }

    public var executablePath: String? { command.executablePath }

    public func scan() async -> PackageScanResult {
        await command.scan(
            id: id, displayName: displayName, arguments: ["tool", "list", "--show-paths", "--color", "never"],
            requiresZeroExit: true, rootArguments: ["tool", "dir"]
        ) { result in
            result.parseLines { line, list in
                if line.hasPrefix("- ") || line.allSatisfy(\.isWhitespace) { return }
                var header = line
                if header.last == "]", let annotation = header.range(of: " [", options: .backwards) {
                    header = header[..<annotation.lowerBound]
                }
                var location: String?
                if header.last == ")", let opening = header.range(of: " (") {
                    let value = header[opening.upperBound...].dropLast()
                    if value.hasPrefix("/") { location = String(value) }
                    header = header[..<opening.lowerBound]
                }
                guard let entry = ParsedPackageList.Entry(versionedHeader: header, location: location) else {
                    list.skipped += 1
                    return
                }
                list.entries.append(entry)
            }
        }
    }
}
