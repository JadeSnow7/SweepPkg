import Foundation
@testable import SweepPkgCore
import Testing

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private func output(
    _ data: Data = Data(), code: Int32 = 0, reason: TerminationReason = .exit,
    truncated: Bool = false, incomplete: Bool = false, diagnostic: String = ""
) -> CommandResult {
    CommandResult(
        exitCode: reason == .exit ? code : nil, terminationStatus: nil, stdout: data, stderr: Data(diagnostic.utf8),
        stdoutTruncated: truncated, stderrTruncated: false, outputMayBeIncomplete: incomplete, reason: reason
    )
}

private actor Runner: CommandRunning {
    struct Call: Equatable {
        let executable: String
        let arguments: [String]
    }

    private let main: CommandResult
    private let auxiliary: CommandResult
    private(set) var calls: [Call] = []

    init(_ main: CommandResult, auxiliary: CommandResult = output(Data("/fixture/root\n".utf8))) {
        self.main = main
        self.auxiliary = auxiliary
    }

    func run(executable: String, arguments: [String], environment: [String: String]) async -> CommandResult {
        #expect(environment == ToolLocator.packageFinderEnvironment)
        calls.append(Call(executable: executable, arguments: arguments))
        return calls.count == 1 ? main : auxiliary
    }
}

private struct Adapter: Sendable, CustomTestStringConvertible {
    let id: String
    let displayName: String
    let icon: String
    let tool: String
    let arguments: [String]
    let auxiliary: [String]?
    let normal: String
    let partial: String
    let skipped: Int
    let make: @Sendable (any CommandRunning, @escaping @Sendable (String) -> URL?) -> any PackageProvider
    let records: [(name: String, version: String, path: String?)]

    var testDescription: String { id }
    var path: String { "/virtual tools/bin/\(tool)" }

    func provider(_ runner: Runner) -> any PackageProvider {
        make(runner) { name in
            #expect(name == tool)
            return URL(fileURLWithPath: path)
        }
    }

    static let withAuxiliaryCommand = all.filter { $0.auxiliary != nil }
    static let withTextOutput = all.filter { ["brew", "gem", "cargo", "uv"].contains($0.tool) }

    static let all = [
        Adapter(
            id: "homebrew_formula", displayName: "Homebrew Formulae", icon: "mug.fill", tool: "brew",
            arguments: ["list", "--formula", "--versions"], auxiliary: ["--prefix"], normal: "brew-formula.txt",
            partial: "brew-skipped.txt", skipped: 2, make: HomebrewFormulaProvider.init,
            records: [
                ("ada-url", "4.1.1_1", "Cellar/ada-url/4.1.1_1"), ("bash", "5.3.10", "Cellar/bash/5.3.10"),
                ("bash", "5.3.20", "Cellar/bash/5.3.20"), ("gh", "2.106.1", "Cellar/gh/2.106.1"),
            ]
        ),
        Adapter(
            id: "homebrew_cask", displayName: "Homebrew Casks", icon: "macwindow", tool: "brew",
            arguments: ["list", "--cask", "--versions"], auxiliary: ["--prefix"], normal: "brew-cask.txt",
            partial: "brew-skipped.txt", skipped: 2, make: HomebrewCaskProvider.init,
            records: [
                ("iterm2", "3.5.10", "Caskroom/iterm2/3.5.10"), ("iterm2", "3.5.2", "Caskroom/iterm2/3.5.2"),
                ("visual-studio-code", "1.96.0", "Caskroom/visual-studio-code/1.96.0"),
            ]
        ),
        Adapter(
            id: "npm", displayName: "npm Global", icon: "shippingbox.fill", tool: "npm",
            arguments: ["ls", "-g", "--depth=0", "--json"], auxiliary: ["root", "-g"], normal: "npm-list.json",
            partial: "npm-skipped.json", skipped: 4, make: NpmProvider.init,
            records: [
                ("@anthropic-ai/claude-code", "2.1.126", "@anthropic-ai/claude-code"), ("pnpm", "10.34.6", "pnpm"),
            ]
        ),
        Adapter(
            id: "pip", displayName: "pip (Python)", icon: "cube.box.fill", tool: "python3",
            arguments: ["-m", "pip", "list", "--format=json", "--verbose"], auxiliary: nil, normal: "pip-list.json",
            partial: "pip-skipped.json", skipped: 4, make: PipProvider.init, records: [("pip", "26.2.2", "lib/site-packages")]
        ),
        Adapter(
            id: "gem", displayName: "Ruby Gems", icon: "diamond.fill", tool: "gem",
            arguments: ["list", "--local"], auxiliary: ["env", "gemdir"], normal: "gem-list.txt",
            partial: "gem-skipped.txt", skipped: 4, make: GemProvider.init,
            records: [
                ("bundler", "4.1.0", nil), ("bundler", "4.2.0", "gems/bundler-4.2.0"),
                ("CFPropertyList", "3.0.8", "gems/CFPropertyList-3.0.8"),
                ("nokogiri", "1.15.0", "gems/nokogiri-1.15.0"), ("nokogiri", "1.16.0", "gems/nokogiri-1.16.0"),
            ]
        ),
        Adapter(
            id: "cargo", displayName: "Cargo (Rust)", icon: "shippingbox.fill", tool: "cargo",
            arguments: ["install", "--list"], auxiliary: nil, normal: "cargo-list.txt",
            partial: "cargo-skipped.txt", skipped: 4, make: CargoProvider.init,
            records: [("cargo-nextest", "0.9.94", nil), ("ripgrep", "14.1.1", nil), ("sweep-cli", "0.1.0", nil)]
        ),
        Adapter(
            id: "uv_tool", displayName: "uv Tools", icon: "bolt.fill", tool: "uv",
            arguments: ["tool", "list", "--show-paths", "--color", "never"], auxiliary: nil, normal: "uv-tool-list.txt",
            partial: "uv-tool-skipped.txt", skipped: 3, make: UvToolProvider.init,
            records: [("httpie", "3.2.4", "httpie"), ("ruff", "0.11.0", "ruff")]
        ),
    ]
}

private func expectFailure(_ result: PackageScanResult, _ adapter: Adapter) {
    if case .failed(let message) = result.status {
        #expect(!message.isEmpty)
    } else {
        Issue.record("Expected failure, got \(result.status)")
    }
    #expect(result.environments.count == 1 && result.environments.first?.status == result.status)
    #expect(result.environments.first?.isComplete == false)
    #expect(result.packages.isEmpty && !result.isComplete)
    #expect(result.executablePath == adapter.path && result.scanDuration > 0)
}

struct ProviderTests {
    @Test(arguments: Adapter.all)
    fileprivate func normalOutputAndExactCommands(_ adapter: Adapter) async throws {
        let runner = Runner(output(try fixture(adapter.normal)))
        let provider = adapter.provider(runner)
        #expect(provider.executablePath == adapter.path && provider.id == adapter.id)
        #expect(provider.displayName == adapter.displayName && provider.iconName == adapter.icon)
        let result = await provider.scan()
        #expect(result.status == .ok && result.isComplete && result.warning == nil)
        #expect(result.providerID == adapter.id && result.displayName == adapter.displayName)
        #expect(result.executablePath == adapter.path && result.scanDuration > 0)
        let env = try #require(result.environments.first)
        #expect(result.environments.count == 1 && env.status == .ok && env.isComplete)
        #expect(env.executablePath == adapter.path && env.packages == result.packages)
        let root = try #require(env.rootPath)
        let normalizer = PathNormalizer(homeDir: NSHomeDirectory(), brewPrefix: adapter.tool == "brew" ? "/fixture/root" : nil)
        let arch = HostInfo.current().arch
        #expect(env.id == EnvironmentID.make(kind: env.kind, normalizedRootPath: normalizer.normalize(root), arch: arch))
        #expect(result.packages.count == adapter.records.count)
        for (package, record) in zip(result.packages, adapter.records) {
            let path = record.path.map { "/fixture/root/\($0)" }
            let identity = PackageIdentity.make(providerID: adapter.id, name: record.name, version: record.version,
                normalizedPath: normalizer.normalize(path ?? root), arch: arch)
            #expect(package.name == record.name && package.version == record.version && package.installPath == path)
            #expect(package.environmentId == env.id && package.environmentLabel == env.label)
            #expect(package.fingerprint == identity.instanceFingerprint && package.instanceId == identity.canonicalKey)
            #expect(package.fingerprint?.range(of: "^[0-9a-f]{16}$", options: .regularExpression) != nil)
        }
        let commands = [adapter.arguments, adapter.auxiliary].compactMap { $0 }
        #expect(await runner.calls == commands.map { Runner.Call(executable: adapter.path, arguments: $0) })
    }

    @Test(arguments: Adapter.all)
    fileprivate func missingToolNeverRuns(_ adapter: Adapter) async {
        let runner = Runner(output())
        let provider = adapter.make(runner) { _ in nil }
        #expect(provider.executablePath == nil)
        let result = await provider.scan()
        #expect(result.status == .notInstalled && result.isComplete && result.packages.isEmpty)
        #expect(result.environments.isEmpty && result.executablePath == nil && result.scanDuration == 0)
        #expect(await runner.calls.isEmpty)
    }

    @Test(arguments: Adapter.all, [TerminationReason.startFailed, .timeout, .signal(9)])
    fileprivate func abnormalTermination(_ adapter: Adapter, _ reason: TerminationReason) async throws {
        let runner = Runner(output(try fixture(adapter.normal), reason: reason, incomplete: true))
        expectFailure(await adapter.provider(runner).scan(), adapter)
        #expect(await runner.calls.count == 1)
    }

    @Test(arguments: Adapter.all, [Int32(0), 1])
    fileprivate func invalidDocument(_ adapter: Adapter, _ code: Int32) async throws {
        // Invalid UTF-8 is a document-level error for the line formats, distinct from a bad row.
        let data = adapter.tool == "npm" || adapter.tool == "python3" ? try fixture("invalid-json.txt") : Data([0xff])
        let runner = Runner(output(data, code: code))
        expectFailure(await adapter.provider(runner).scan(), adapter)
        #expect(await runner.calls.count == 1)
    }

    @Test(arguments: Adapter.all)
    fileprivate func validOutputWithNonzeroExit(_ adapter: Adapter) async throws {
        let runner = Runner(output(try fixture(adapter.normal), code: 7, diagnostic: "reported problem"))
        let result = await adapter.provider(runner).scan()
        if adapter.id == "npm" {
            #expect(result.status == .ok && result.isComplete && result.packages.count == adapter.records.count)
            #expect(result.warning?.contains("7") == true && result.warning?.contains("reported problem") == true)
        } else {
            expectFailure(result, adapter)
        }
    }

    @Test(arguments: Adapter.all)
    fileprivate func skippedEntriesAreCounted(_ adapter: Adapter) async throws {
        let runner = Runner(output(try fixture(adapter.partial)))
        let result = await adapter.provider(runner).scan()
        #expect(result.status == .ok && !result.isComplete)
        #expect(result.warning?.contains("Skipped \(adapter.skipped) ") == true)
        #expect(result.packages.count == 1)
    }

    @Test(arguments: Adapter.all, [true, false])
    fileprivate func incompleteOutput(_ adapter: Adapter, _ truncated: Bool) async throws {
        let data = try fixture(adapter.normal)
        let runner = Runner(output(data, truncated: truncated, incomplete: !truncated))
        let result = await adapter.provider(runner).scan()
        #expect(result.status == .ok && !result.isComplete && result.packages.count == adapter.records.count)

        let clipped = Runner(output(Data(data.prefix(2)), truncated: truncated, incomplete: !truncated))
        let partial = await adapter.provider(clipped).scan()
        #expect(partial.status == .ok && !partial.isComplete && partial.packages.isEmpty)
    }

    @Test(arguments: Adapter.withAuxiliaryCommand)
    fileprivate func unavailableRootOmitsOnlyPaths(_ adapter: Adapter) async throws {
        let data = try fixture(adapter.normal)
        let path = Data("/unreliable".utf8)
        for auxiliary in [
            output(path, code: 1), output(path, reason: .timeout), output(path, truncated: true),
            output(path, incomplete: true), output(),
        ] {
            let runner = Runner(output(data), auxiliary: auxiliary)
            let result = await adapter.provider(runner).scan()
            #expect(result.status == .ok && result.isComplete && result.warning == nil)
            #expect(result.packages.count == adapter.records.count && result.packages.allSatisfy { $0.installPath == nil })
        }
    }

    @Test(arguments: Adapter.all)
    fileprivate func emptyList(_ adapter: Adapter) async throws {
        let empty = try fixture("brew-cask-empty.txt")
        let inputs: [Data]
        switch adapter.id {
        case "npm": inputs = [Data("{}".utf8), Data(#"{"dependencies":{}}"#.utf8)]
        case "cargo", "uv_tool": inputs = [empty, Data(" \t\n".utf8)]
        case "pip": inputs = [empty, Data(" \t\n".utf8), Data("[]".utf8)]
        default: inputs = [empty]
        }
        for input in inputs {
            let result = await adapter.provider(Runner(output(input))).scan()
            #expect(result.status == .ok && result.isComplete && result.packages.isEmpty && result.warning == nil)
        }
    }

    @Test(arguments: Adapter.all)
    fileprivate func caseInsensitiveSortBreaksTiesWithVersionThenOriginalName(_ adapter: Adapter) async {
        let input: String
        switch adapter.tool {
        case "npm":
            input = #"{"dependencies":{"b":{"version":"1"},"a":{"version":"1"},"A":{"version":"9"}}}"#
        case "python3":
            input = #"[{"name":"b","version":"1"},{"name":"a","version":"1"},{"name":"A","version":"9"}]"#
        case "cargo": input = "b v1:\na v1:\nA v9:"
        case "uv": input = "b v1\na v1\nA v9"
        case "gem": input = "b (1)\na (1)\nA (9)"
        default: input = "b 1\na 1\nA 9"
        }
        let result = await adapter.provider(Runner(output(Data(input.utf8)))).scan()
        #expect(result.packages.map(\.name) == ["a", "A", "b"])
    }

    @Test(arguments: Adapter.withTextOutput)
    fileprivate func failedTextCommandWithoutParsableRows(_ adapter: Adapter) async {
        for text in ["", "malformed"] {
            let runner = Runner(output(Data(text.utf8), code: 2, diagnostic: "list unavailable"))
            expectFailure(await adapter.provider(runner).scan(), adapter)
        }
    }

    @Test(arguments: Adapter.withTextOutput)
    fileprivate func clippedTextRetainsOnlyCompleteRows(_ adapter: Adapter) async {
        let input: String
        switch adapter.tool {
        case "gem": input = "valid (2)\nclipped (1."
        case "cargo": input = "valid v2:\nclipped v1:"
        case "uv": input = "valid v2\nclipped v1."
        default: input = "valid 2\nclipped 1."
        }
        let result = await adapter.provider(Runner(output(Data(input.utf8), truncated: true))).scan()
        #expect(result.status == .ok && !result.isComplete)
        #expect(result.packages.map(\.name) == ["valid"] && result.packages.map(\.version) == ["2"])
    }

    @Test func cargoInstallationRootAndSharedBinaryPaths() async throws {
        for value in [nil, "", "relative"] as [String?] {
            #expect(CargoProvider.rootPath(cargoHome: value) == NSHomeDirectory() + "/.cargo")
        }
        #expect(CargoProvider.rootPath(cargoHome: "/custom/cargo") == "/custom/cargo")
        let runner = Runner(output(try fixture("cargo-list.txt")))
        let provider = CargoProvider(runner: runner, toolFinder: { _ in URL(fileURLWithPath: "/bin/cargo") })
        let result = await provider.scan()
        let env = try #require(result.environments.first)
        #expect(env.rootPath == CargoProvider.rootPath(cargoHome: ProcessInfo.processInfo.environment["CARGO_HOME"]))
        #expect(result.packages.count == 3 && result.packages.allSatisfy { $0.installPath == nil })
        #expect(Set(result.packages.compactMap(\.fingerprint)).count == 1)
    }

    @Test func uvEmptyInstallationDiagnosticIsSuccessful() async {
        let runner = Runner(output(diagnostic: "No tools installed"))
        let result = await UvToolProvider(runner: runner, toolFinder: { _ in URL(fileURLWithPath: "/uv") }).scan()
        #expect(result.status == .ok && result.isComplete && result.warning == nil && result.packages.isEmpty)
        #expect(await runner.calls.count == 1)
    }

    @Test func uvToolDirOnlySuppliesMissingPaths() async throws {
        var data = try fixture("uv-tool-no-paths.txt")
        data.append(Data("black v25.1.0 (/explicit/black env)\n".utf8))
        for auxiliary in [output(Data("/fallback\n".utf8)), output(Data("/unreliable".utf8), code: 1)] {
            let runner = Runner(output(data), auxiliary: auxiliary)
            let result = await UvToolProvider(runner: runner, toolFinder: { _ in URL(fileURLWithPath: "/uv") }).scan()
            #expect(result.status == .ok && result.isComplete && result.warning == nil)
            #expect(result.packages.map(\.name) == ["black", "httpie", "ruff"])
            let paths: [String?] = auxiliary.exitCode == 0
                ? ["/explicit/black env", "/fallback/httpie", "/fallback/ruff"] : ["/explicit/black env", nil, nil]
            #expect(result.packages.map(\.installPath) == paths)
            #expect(await runner.calls.map(\.arguments) == [["tool", "list", "--show-paths", "--color", "never"], ["tool", "dir"]])
        }
    }

    @Test(arguments: ["[]", "null", "", #"{"dependencies":null}"#, #"{"dependencies":[]}"#, #"{"dependencies":{},}"#])
    func npmRejectsInvalidRootOrDependencies(_ input: String) async {
        let provider = NpmProvider(runner: Runner(output(Data(input.utf8))), toolFinder: { _ in URL(fileURLWithPath: "/npm") })
        let result = await provider.scan()
        guard case .failed = result.status else { Issue.record("Expected invalid npm document to fail"); return }
        #expect(!result.isComplete && result.packages.isEmpty)
    }

    @Test func npmNonzeroExitAndSkippedEntryKeepBothWarnings() async throws {
        let provider = NpmProvider(runner: Runner(output(try fixture("npm-skipped.json"), code: 1)), toolFinder: {
            _ in URL(fileURLWithPath: "/npm")
        })
        let result = await provider.scan()
        #expect(result.status == .ok && !result.isComplete && result.packages.map(\.name) == ["docx"])
        #expect(result.warning?.contains("code 1") == true && result.warning?.contains("Skipped 4 ") == true)
    }

    @Test(arguments: ["{}", "null", "[{},]"])
    func pipRequiresArray(_ input: String) async {
        let provider = PipProvider(runner: Runner(output(Data(input.utf8))), toolFinder: { _ in URL(fileURLWithPath: "/python3") })
        let result = await provider.scan()
        guard case .failed = result.status else { Issue.record("Expected invalid pip document to fail"); return }
        #expect(!result.isComplete && result.packages.isEmpty)
    }
}

extension ProviderTests {
    @Test func defaultGemPathsUseInstalledEvidencePerVersion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("gems/lib-1"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("gems/lib-2"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("specifications/default"), withIntermediateDirectories: true)
        for version in [2, 3] {
            try Data().write(to: root.appendingPathComponent("specifications/default/lib-\(version).gemspec"))
        }
        let runner = Runner(output(Data("lib (1, default: 2, default: 3, default: 4)".utf8)), auxiliary: output(Data(root.path.utf8)))
        let result = await GemProvider(runner: runner, toolFinder: { _ in URL(fileURLWithPath: "/bin/sh") }).scan()
        #expect(result.packages.map(\.installPath) == ["gems/lib-1", "gems/lib-2", "specifications/default/lib-3.gemspec", nil].map {
            $0.map { root.appendingPathComponent($0).path }
        })
        let unknown = try #require(result.packages.last)
        let environment = try #require(result.environments.first?.rootPath)
        let identity = PackageIdentity.make(providerID: "gem", name: "lib", version: "4",
                                            normalizedPath: PathNormalizer(homeDir: NSHomeDirectory()).normalize(environment),
                                            arch: HostInfo.current().arch)
        #expect(unknown.instanceId == identity.canonicalKey)
        #expect(BrokenPathChecker.check(results: [result]).issues.isEmpty)
    }
}
