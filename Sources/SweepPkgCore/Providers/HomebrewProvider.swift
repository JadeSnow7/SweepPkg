import Foundation

public struct HomebrewFormulaProvider: PackageProvider {
    public let id = "homebrew_formula"
    public let displayName = "Homebrew Formulae"
    public let iconName = "mug.fill"
    private let command: ProviderCommand

    public init(
        runner: any CommandRunning = ProcessRunner(config: .packageFinder),
        toolFinder: @escaping @Sendable (String) -> URL? = ToolLocator.find
    ) {
        command = ProviderCommand(tool: "brew", runner: runner, toolFinder: toolFinder)
    }

    public var executablePath: String? { command.executablePath }

    public func scan() async -> PackageScanResult {
        await command.scan(
            id: id, displayName: displayName, arguments: ["list", "--formula", "--versions"],
            requiresZeroExit: true, rootArguments: ["--prefix"], relativePath: { entry, _ in "Cellar/\(entry.name)/\(entry.version)" },
            parse: parseHomebrew
        )
    }
}

public struct HomebrewCaskProvider: PackageProvider {
    public let id = "homebrew_cask"
    public let displayName = "Homebrew Casks"
    public let iconName = "macwindow"
    private let command: ProviderCommand

    public init(
        runner: any CommandRunning = ProcessRunner(config: .packageFinder),
        toolFinder: @escaping @Sendable (String) -> URL? = ToolLocator.find
    ) {
        command = ProviderCommand(tool: "brew", runner: runner, toolFinder: toolFinder)
    }

    public var executablePath: String? { command.executablePath }

    public func scan() async -> PackageScanResult {
        await command.scan(
            id: id, displayName: displayName, arguments: ["list", "--cask", "--versions"],
            requiresZeroExit: true, rootArguments: ["--prefix"], relativePath: { entry, _ in "Caskroom/\(entry.name)/\(entry.version)" },
            parse: parseHomebrew
        )
    }
}

private func parseHomebrew(_ result: CommandResult) -> ParsedPackageList? {
    result.parseLines { line, list in
        let words = line.split(whereSeparator: \.isWhitespace)
        guard let name = words.first else { return }
        if words.count == 1 { list.skipped += 1 }
        for version in words.dropFirst() {
            list.entries.append(.init(name: String(name), version: String(version)))
        }
    }
}
