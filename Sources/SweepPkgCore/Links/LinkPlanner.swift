import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct LinkInputError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

public struct LinkPlanner: Sendable {
    private let analyzer: LinkAnalyzer
    public init(analyzer: LinkAnalyzer = LinkAnalyzer()) { self.analyzer = analyzer }

    public func repair(scopes: [String] = []) async throws -> OperationPlanDocument {
        let check = await analyzer.check(scopes: scopes)
        var steps = [OperationStep]()
        if let brew = analyzer.brew {
            for formula in check.unlinkedFormulae {
                steps.append(try brewStep("link", formula.name, brew: brew, safety: .safe, reason: "Installed formula is unlinked"))
            }
        }
        var warnings = check.warnings
        for issue in check.brokenSymlinks {
            if LinkFileSystem.protectsShellConfig(issue.path) {
                warnings.append("Preserving shell configuration: \(issue.path)")
                continue
            }
            let parent = URL(fileURLWithPath: issue.path).deletingLastPathComponent().path
            var info = stat()
            guard stat(parent, &info) == 0 else { throw LinkFileSystem.failure("stat", parent) }
            steps.append(.init(action: "remove_broken_symlink", target: issue.path, arguments: [issue.rawTarget],
                               safety: .safe, reasons: ["Broken symlink to \(issue.rawTarget)"], parentIdentity: FileIdentity(info)))
        }
        return OperationPlanDocument(command: "link repair", steps: steps, warnings: warnings)
    }

    public func switchFormula(_ name: String) async throws -> OperationPlanDocument {
        guard let brew = analyzer.brew else { throw LinkError("Homebrew executable not found.") }
        let installed = try await analyzer.installedFormulae()
        let candidates = installed.filter { $0.name == name || $0.identifier == name }
        guard let target = candidates.first else { throw LinkError("Formula is not installed: \(name)") }
        guard candidates.count == 1 else { throw LinkError("Ambiguous formula \(name). Use a fully qualified tap name.") }

        func conflicts(_ first: InstalledFormula, with second: InstalledFormula) -> Bool {
            let names = first.conflictsWith ?? []
            return names.contains(second.name) || names.contains(second.identifier)
        }
        let family = target.name.prefix { $0 != "@" }
        let siblings = installed.filter {
            $0.identifier != target.identifier && $0.linkedKeg != nil
                && ($0.name.prefix { $0 != "@" } == family || conflicts(target, with: $0) || conflicts($0, with: target))
        }.sorted { $0.identifier < $1.identifier }
        var steps = try siblings.map {
            try brewStep("unlink", $0.identifier, brew: brew, safety: .caution, reason: "Currently linked; conflicts with \(target.identifier)")
        }
        let flags = target.kegOnly ? ["--force", "--overwrite"] : ["--overwrite"]
        steps.append(try brewStep("link", target.identifier, brew: brew, flags: flags, safety: target.kegOnly ? .blocked : .caution,
                                  reason: target.kegOnly ? "Formula is keg-only; linking requires --force" : "Overwrite conflicting links"))
        return OperationPlanDocument(command: "link switch", steps: steps)
    }

    private func brewStep(_ action: String, _ formula: String, brew: String, flags: [String] = [],
                          safety: OperationSafety, reason: String) throws -> OperationStep {
        guard !formula.isEmpty, !formula.hasPrefix("-"), !formula.utf8.contains(0) else {
            throw LinkError("Invalid formula name in Homebrew metadata: \(formula)")
        }
        return OperationStep(action: "brew_" + action, target: formula, provider: "homebrew_formula", executable: brew,
                             arguments: [action] + flags + [formula], safety: safety, reasons: [reason])
    }

    public static func relink(from: String, to: String, scopes: [String], allowMissing: Bool = false) throws -> OperationPlanDocument {
        guard !from.isEmpty, !to.isEmpty, !from.utf8.contains(0), !to.utf8.contains(0) else {
            throw LinkInputError(message: "--from and --to must be nonempty paths.")
        }
        func absolute(_ path: String) -> String {
            // Prefixes can refer to unmounted volumes. Normalize lexically without resolving symlinks.
            PathNormalizer(homeDir: "").normalize(URL(fileURLWithPath: path, isDirectory: false).absoluteURL.path)
        }
        let old = absolute(from), new = absolute(to)
        guard old != new else { throw LinkInputError(message: "--from and --to must be distinct paths.") }
        guard !scopes.isEmpty else { throw LinkInputError(message: "Pass --scope to select a directory to scan.") }

        var steps = [OperationStep]()
        var warnings = [String]()
        var visited = Set<FileIdentity>()
        func walk(_ dir: String, fd: Int32, depth: Int) throws {
            defer { close(fd) }
            var parent = stat()
            guard fstat(fd, &parent) == 0 else { throw LinkFileSystem.failure("fstat", dir) }
            let identity = FileIdentity(parent)
            guard visited.insert(identity).inserted else { return }
            for name in try directoryNames(descriptor: fd) where name != ".git" {
                let path = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name, isDirectory: false).path
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw LinkFileSystem.failure("fstatat", path) }
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    if depth == 32 { warnings.append("Depth limit reached: \(path)"); continue }
                    let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else { throw LinkFileSystem.failure("openat", path) }
                    try walk(path, fd: child, depth: depth + 1)
                case S_IFLNK:
                    let raw = try LinkFileSystem.rawTarget(name, in: fd)
                    guard containsPath(old, raw) else { continue }
                    if LinkFileSystem.protectsShellConfig(path) {
                        warnings.append("Preserving shell configuration: \(path)")
                        continue
                    }
                    let suffix = raw.dropFirst(old.count).drop(while: { $0 == "/" })
                    let destination = suffix.isEmpty ? new : (new == "/" ? "/" : new + "/") + suffix
                    let exists = FileManager.default.fileExists(atPath: destination)
                    let safety: OperationSafety = exists ? .safe : (allowMissing ? .caution : .blocked)
                    steps.append(.init(action: "relink_symlink", target: path, arguments: [raw, destination], safety: safety,
                                       reasons: [exists ? "Update symlink target" : "New symlink target does not exist"], parentIdentity: identity))
                default: continue
                }
            }
        }
        for scope in Set(scopes).sorted() {
            guard !scope.isEmpty, !scope.utf8.contains(0) else { throw LinkInputError(message: "Pass a nonempty --scope directory.") }
            let dir = absolute(scope)
            let physical = canonicalPath(dir)
            guard let physical, physical != "/", !physical.split(separator: "/").contains(".git") else {
                throw LinkInputError(message: "--scope must select an existing directory outside .git and below /: \(scope)")
            }
            let fd = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else {
                throw LinkInputError(message: "--scope must be a directory other than /, .git, or a symlink: \(scope)")
            }
            try walk(dir, fd: fd, depth: 0)
        }
        return OperationPlanDocument(command: "link relink", steps: steps.sorted { $0.target < $1.target }, warnings: warnings.sorted())
    }
}
