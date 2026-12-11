import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

struct WorktreeCandidate: Sendable {
    let path: String
    var repo: String?
    var source: WorktreeSource
    var registration: WorktreeRegistration?
}

struct WorktreeRegistration: Sendable {
    let path: String
    var head: String?
    var branch: String?
    var detached = false
    var locked = false
    var prunable = false
    var bare = false

    // NUL termination preserves spaces, newlines and Git's optional lock/prune reasons.
    static func parse(_ output: String) -> [Self] {
        output.components(separatedBy: "\0\0").compactMap { block in
            let fields = block.split(separator: "\0")
            guard let first = fields.first, first.hasPrefix("worktree ") else { return nil }
            var item = Self(path: String(first.dropFirst("worktree ".count)))
            for field in fields.dropFirst() {
                if field.hasPrefix("HEAD ") {
                    let hash = field.dropFirst(5)
                    if hash.contains(where: { $0 != "0" }) { item.head = String(hash) }
                }
                if field.hasPrefix("branch refs/heads/") { item.branch = String(field.dropFirst("branch refs/heads/".count)) }
                let key = field.prefix { $0 != " " }
                switch key {
                case "locked": item.locked = true
                case "prunable": item.prunable = true
                case "detached": item.detached = true
                case "bare": item.bare = true
                default: break
                }
            }
            return item
        }
    }
}

struct WorktreeDiscovery {
    static let excluded: Set<String> = ["node_modules", ".build", "target", ".venv", "venv", "DerivedData", ".git"]
    let roots: [(path: String, source: WorktreeSource)]
    var candidates = [String: WorktreeCandidate]()
    var repositoriesByGitDir = [String: String]()
    var warnings = Set<String>()

    init(roots explicit: [String], home: String, includeAIRoots: Bool) {
        var paths = [String: WorktreeSource]()
        for root in explicit.isEmpty ? ["."] : explicit {
            paths[Self.entryPath(root)] = .workspace
        }
        if includeAIRoots {
            for source in [WorktreeSource.t3, .codex, .cursor] {
                let path = Self.entryPath(home + "/." + source.rawValue + "/worktrees")
                if fileInfo(path) != nil { paths[path] = source }
            }
        }
        roots = paths.map { (path: $0.key, source: $0.value) }.sorted { $0.path < $1.path }
    }

    // Resolve parent aliases (e.g. /var on macOS), preserving a final symlink as its own audited entry.
    static func entryPath(_ path: String) -> String {
        let url = URL(fileURLWithPath: path)
        if fileInfo(url.path).map({ $0.st_mode & S_IFMT }) != S_IFLNK {
            return canonicalPath(url.path) ?? url.path
        }
        let parent = url.deletingLastPathComponent().path
        guard let resolved = canonicalPath(parent) else { return url.path }
        return URL(fileURLWithPath: resolved).appendingPathComponent(url.lastPathComponent).path
    }

    mutating func discover(maxDepth: Int) {
        for root in roots {
            visit(root.path, source: root.source, depth: maxDepth)
        }
    }

    private mutating func visit(_ path: String, source: WorktreeSource, depth: Int) {
        guard let info = fileInfo(path) else {
            warnings.insert("Cannot inspect path: " + path)
            return
        }
        let type = info.st_mode & S_IFMT
        if type == S_IFLNK {
            let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
            let context = path.lowercased().split(separator: "/").contains { $0.contains("worktree") }
            if source != .workspace || context || target?.lowercased().contains("worktree") == true
                || fileInfo(path + "/.git") != nil {
                var directory: ObjCBool = false
                if !FileManager.default.fileExists(atPath: path, isDirectory: &directory) || directory.boolValue {
                    add(path, repo: nil, source: source)
                }
            }
            return
        }
        guard type == S_IFDIR else { return }
        let marker = path + "/.git"
        switch fileInfo(marker).map({ $0.st_mode & S_IFMT }) {
        case S_IFDIR:
            if let gitDir = canonicalPath(marker) {
                repositoriesByGitDir[gitDir] = path
                add(path, repo: path, source: source)
            }
        case S_IFREG:
            let repo = Self.linkedRepository(marker)
            if let repo, let gitDir = canonicalPath(repo + "/.git") {
                repositoriesByGitDir[gitDir] = repo
            }
            add(path, repo: repo, source: source)
        default: break
        }
        guard depth > 0 else { return }
        do {
            for name in try directoryNames(at: path) where !Self.excluded.contains(name) {
                visit(URL(fileURLWithPath: path).appendingPathComponent(name).path, source: source, depth: depth - 1)
            }
        } catch {
            warnings.insert("Cannot read directory: " + path)
        }
    }

    private mutating func add(_ path: String, repo: String?, source: WorktreeSource) {
        if candidates[path] == nil || source != .workspace {
            candidates[path] = WorktreeCandidate(path: path, repo: repo, source: source)
        }
    }

    static func linkedRepository(_ marker: String) -> String? {
        guard fileInfo(marker).map({ $0.st_mode & S_IFMT }) == S_IFREG,
              let line = try? String(contentsOfFile: marker, encoding: .utf8).trimmingCharacters(in: .newlines),
              line.hasPrefix("gitdir: ") else { return nil }
        let base = URL(fileURLWithPath: marker).deletingLastPathComponent()
        let admin = URL(fileURLWithPath: String(line.dropFirst(8)), relativeTo: base)
        let common: URL
        let commonFile = admin.appendingPathComponent("commondir")
        if fileInfo(commonFile.path).map({ $0.st_mode & S_IFMT }) == S_IFREG,
           let relative = try? String(contentsOf: commonFile, encoding: .utf8) {
            common = URL(fileURLWithPath: relative.trimmingCharacters(in: .newlines),
                         relativeTo: URL(fileURLWithPath: admin.path, isDirectory: true))
        } else {
            // A missing admin directory still identifies the former owner in Git's worktrees layout.
            let worktrees = admin.deletingLastPathComponent()
            guard worktrees.lastPathComponent == "worktrees" else { return nil }
            common = worktrees.deletingLastPathComponent()
        }
        let path = canonicalPath(common.path) ?? common.standardizedFileURL.path
        guard URL(fileURLWithPath: path).lastPathComponent == ".git" else { return nil }
        return URL(fileURLWithPath: path).deletingLastPathComponent().path
    }

    mutating func register(_ registration: WorktreeRegistration, repo: String) {
        let path = Self.entryPath(registration.path)
        let source = roots.first { $0.source != .workspace && containsPath($0.path, path) }?.source
        var item = candidates[path] ?? WorktreeCandidate(path: path, source: source ?? .registered)
        // A stale registration can refer to a path now occupied by a different repository.
        if let owner = item.repo, owner != repo {
            warnings.insert("Conflicting worktree registration for \(path) in \(repo)")
            return
        }
        item.repo = repo
        item.registration = registration
        candidates[path] = item
    }
}
