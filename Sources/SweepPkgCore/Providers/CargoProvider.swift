import Foundation

public struct CargoProvider: PackageProvider {
    public let id = "cargo"
    public let displayName = "Cargo (Rust)"
    public let iconName = "shippingbox.fill"
    private let command: ProviderCommand

    public init(
        runner: any CommandRunning = ProcessRunner(config: .packageFinder),
        toolFinder: @escaping @Sendable (String) -> URL? = ToolLocator.find
    ) {
        let root = Self.rootPath(cargoHome: ProcessInfo.processInfo.environment["CARGO_HOME"])
        let discoverer = SingleEnvironmentDiscoverer(tool: "cargo", toolFinder: toolFinder, rootPath: root)
        command = ProviderCommand(tool: "cargo", runner: runner, discoverer: discoverer)
    }

    static func rootPath(cargoHome: String?) -> String {
        if let cargoHome, cargoHome.hasPrefix("/") { return cargoHome }
        return NSHomeDirectory() + "/.cargo"
    }

    public var executablePath: String? { command.executablePath }

    public func scan() async -> PackageScanResult {
        await command.scan(id: id, displayName: displayName, arguments: ["install", "--list"], requiresZeroExit: true) { result in
            result.parseLines { line, list in
                if line.first == " " || line.first == "\t" || line.allSatisfy(\.isWhitespace) { return }
                guard line.last == ":" else {
                    list.skipped += 1
                    return
                }
                var header = line.dropLast()
                if header.last == ")", let source = header.range(of: " (") {
                    header = header[..<source.lowerBound]
                }
                guard let entry = ParsedPackageList.Entry(versionedHeader: header) else {
                    list.skipped += 1
                    return
                }
                list.entries.append(entry)
            }
        }
    }
}
