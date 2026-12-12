import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct InstalledFormula: Decodable {
    struct Keg: Decodable {}
    let name: String
    let fullName: String?
    let linkedKeg: String?
    let kegOnly: Bool
    let conflictsWith: [String]?
    let installed: [Keg]
    var identifier: String { fullName ?? name }
}

public struct LinkAnalyzer: Sendable {
    private let environment: [String: String]
    private let homeDir: String
    private let runner: any CommandRunning
    private let scanResults: [PackageScanResult]
    let brew: String?

    public init(environment: [String: String] = ProcessInfo.processInfo.environment, homeDir: String? = nil,
                runner: any CommandRunning = ProcessRunner(config: .packageFinder),
                toolFinder: (@Sendable (String) -> URL?)? = nil, scanResults: [PackageScanResult] = []) {
        self.environment = environment
        self.homeDir = homeDir ?? environment["HOME"] ?? NSHomeDirectory()
        self.runner = runner
        self.scanResults = scanResults
        let finder = toolFinder ?? { ToolLocator.find($0, environment: environment) }
        brew = finder("brew")?.absoluteURL.path
    }

    private var brewBin: String? {
        if let prefix = environment["HOMEBREW_PREFIX"] { return prefix + "/bin" }
        return brew.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
    }

    func installedFormulae() async throws -> [InstalledFormula] {
        guard let brew else { return [] }
        let result = await runner.run(executable: brew, arguments: ["info", "--json=v2", "--installed"],
                                      environment: ToolLocator.packageFinderEnvironment(from: environment))
        guard result.reason == .exit, result.exitCode == 0, !result.stdoutTruncated, !result.outputMayBeIncomplete else {
            let detail = String(decoding: result.stderr.prefix(1024), as: UTF8.self)
            throw LinkError("brew info failed (\(result.reason), exit \(result.exitCode.map(String.init) ?? "unknown"), incomplete: \(result.stdoutTruncated || result.outputMayBeIncomplete)): \(detail)")
        }
        struct Info: Decodable { let formulae: [InstalledFormula] }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Info.self, from: result.stdout).formulae.filter { !$0.installed.isEmpty }
    }

    public func check(scopes: [String] = []) async -> LinkCheckDocument {
        var warnings = scanResults.compactMap { result -> String? in
            if case .failed(let detail) = result.status { return "\(result.providerID): \(detail)" }
            return result.warning.map { "\(result.providerID): \($0)" }
        }
        let shadowing = shadowingIssues(warnings: &warnings)
        let unlinked: [UnlinkedFormula]
        do {
            unlinked = try await installedFormulae().filter { $0.linkedKeg == nil && !$0.kegOnly }
                .map { UnlinkedFormula(name: $0.identifier) }.sorted { $0.name < $1.name }
        } catch {
            unlinked = []
            warnings.append("Homebrew: " + error.localizedDescription)
        }
        let broken = brokenSymlinks(scopes: scopes, warnings: &warnings)
        return LinkCheckDocument(summary: .init(shadowingCount: shadowing.count, unlinkedFormulaCount: unlinked.count,
                                                 brokenSymlinkCount: broken.count),
                                 shadowing: shadowing, unlinkedFormulae: unlinked, brokenSymlinks: broken, warnings: warnings.sorted())
    }

    private func brokenSymlinks(scopes: [String], warnings: inout [String]) -> [BrokenSymlinkIssue] {
        var found = [String: BrokenSymlinkIssue]()
        func record(_ path: String, source: String) {
            guard found[path] == nil, LinkFileSystem.isBroken(path) else { return }
            do { found[path] = try BrokenSymlinkIssue(path: path, rawTarget: LinkFileSystem.rawTarget(path), source: source) }
            catch { warnings.append(error.localizedDescription) }
        }
        for issue in BrokenPathChecker.check(results: scanResults).issues where issue.issue == .brokenSymlink {
            record(issue.path, source: issue.provider)
        }
        let common = [brewBin, homeDir + "/.local/bin", homeDir + "/.cargo/bin"].compactMap { $0 }
        for dir in Set(common + scopes).sorted() {
            if !scopes.contains(dir) && !FileManager.default.fileExists(atPath: dir) { continue }
            let base = URL(fileURLWithPath: dir, isDirectory: true)
            do {
                for name in try FileManager.default.contentsOfDirectory(atPath: base.path) {
                    record(base.appendingPathComponent(name).path, source: scopes.contains(dir) ? "scope" : "bin")
                }
            } catch { warnings.append("\(dir): \(error.localizedDescription)") }
        }
        return found.values.sorted { $0.path < $1.path }
    }

    private struct Matches {
        var identities = Set<FileIdentity>()
        var paths = Set<String>()
        var executables = [PathExecutable]()
    }

    func pathIndex(warnings: inout [String]) -> [String: [PathExecutable]] {
        var commands = [String: Matches]()
        var visited = Set<String>()
        for dir in environment["PATH"]?.components(separatedBy: ":") ?? [] {
            let base = URL(fileURLWithPath: dir.isEmpty ? "." : dir, isDirectory: true)
            guard visited.insert(base.path).inserted, FileManager.default.fileExists(atPath: base.path) else { continue }
            do {
                for name in try FileManager.default.contentsOfDirectory(atPath: base.path) {
                    let path = base.appendingPathComponent(name).path
                    var info = stat()
                    guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, access(path, X_OK) == 0,
                          let real = canonicalPath(path) else { continue }
                    let identity = FileIdentity(info)
                    guard commands[name, default: Matches()].identities.insert(identity).inserted,
                          commands[name, default: Matches()].paths.insert(real).inserted else { continue }
                    let owner = ecosystem(real) ?? ecosystem(path) ?? "custom"
                    commands[name, default: Matches()].executables.append(.init(path: path, realPath: real, ecosystem: owner))
                }
            } catch { warnings.append("\(base.path): \(error.localizedDescription)") }
        }
        return commands.mapValues(\.executables)
    }

    private func shadowingIssues(warnings: inout [String]) -> [ShadowingIssue] {
        pathIndex(warnings: &warnings).compactMap { name, matches in
            guard matches.count > 1, let active = matches.first else { return nil }
            return ShadowingIssue(command: name, active: active, shadowed: Array(matches.dropFirst()))
        }.sorted { $0.command < $1.command }
    }

    private func ecosystem(_ path: String) -> String? {
        let components = path.split(separator: "/")
        if path.hasPrefix((environment["CARGO_HOME"] ?? homeDir + "/.cargo") + "/bin/") { return "cargo" }
        if path.contains("/uv/tools/") || environment["UV_TOOL_BIN_DIR"].map({ path.hasPrefix($0 + "/") }) == true { return "uv_tool" }
        if components.contains("node_modules") || components.contains(".npm-global") || components.contains(".nvm") { return "npm" }
        if components.contains(".venv") || components.contains("venv") || components.contains("site-packages")
            || path.contains("/Library/Python/") || components.contains(".pyenv") { return "pip" }
        if components.contains(".gem") || components.contains("gems") || components.contains(".rbenv") { return "gem" }
        if path.contains("/Cellar/") || path.hasPrefix("/opt/homebrew/") || brewBin.map({ path.hasPrefix($0 + "/") }) == true { return "homebrew" }
        if ["/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/"].contains(where: path.hasPrefix) { return "system" }
        return nil
    }
}
