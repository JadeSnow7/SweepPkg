import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct WorktreeAnalyzer: Sendable {
    private let runner: any CommandRunning
    private let gitPath: String?
    private let homeDirectory: String

    public init(runner: any CommandRunning = ProcessRunner(), gitPath: String? = ToolLocator.find("git")?.path,
                homeDirectory: String = NSHomeDirectory()) {
        self.runner = runner
        self.gitPath = gitPath
        self.homeDirectory = homeDirectory
    }

    public func analyze(roots: [String] = [], includeAIRoots: Bool = true, maxDepth: Int = 3,
                        staleDaysThreshold: Int = 14, onlyReclaimable: Bool = false,
                        now: Date = Date()) async -> WorktreesDocument {
        precondition(maxDepth >= 0 && staleDaysThreshold >= 0)
        var scan = WorktreeDiscovery(roots: roots, home: homeDirectory, includeAIRoots: includeAIRoots)
        let roots = scan.roots.map(\.path)
        guard let gitPath else {
            return .init(now: now, threshold: staleDaysThreshold, roots: roots, repositories: [], records: [],
                         onlyReclaimable: onlyReclaimable, warnings: ["Git executable not found."])
        }
        let git = WorktreeGit(runner: runner, executable: gitPath)
        scan.discover(maxDepth: maxDepth)
        var repositories = [WorktreeRepository]()
        var branches = [String: GitDefaultBranch]()
        // Finish registration before scheduling inspections so out-of-root entries participate in deduplication.
        for path in scan.repositoriesByGitDir.values.sorted() {
            let list = await git.run(path, ["worktree", "list", "--porcelain", "-z"])
            if let output = list.text {
                for entry in WorktreeRegistration.parse(output) { scan.register(entry, repo: path) }
            } else {
                scan.warnings.insert("Cannot list registered worktrees: " + path)
            }
            branches[path] = await git.defaultBranch(in: path)
        }
        let records = await withTaskGroup(of: WorktreeRecord.self) { group in
            var pending = scan.candidates.values.makeIterator()
            var records = [WorktreeRecord]()
            func submitNext() {
                guard let item = pending.next() else { return }
                let branch = item.repo.flatMap { branches[$0] }
                group.addTask { await git.inspect(item, defaultBranch: branch, now: now, threshold: staleDaysThreshold) }
            }
            for _ in 0..<6 { submitNext() }
            for await record in group {
                records.append(record)
                submitNext()
            }
            return records
        }
        let byRepo = Dictionary(grouping: records, by: \.repoPath)
        for (gitDir, path) in scan.repositoriesByGitDir {
            let entries = byRepo[path] ?? []
            let pack = gitDir + "/objects/pack"
            var appleDouble = 0
            if fileInfo(pack) != nil {
                do {
                    appleDouble = try directoryNames(at: pack).filter {
                        $0.hasPrefix("._") && fileInfo(pack + "/" + $0).map { $0.st_mode & S_IFMT } == S_IFREG
                    }.count
                } catch { scan.warnings.insert("Cannot read Git pack directory: " + pack) }
            }
            repositories.append(.init(id: path, name: URL(fileURLWithPath: path).lastPathComponent,
                                      path: path, gitDir: gitDir, defaultBranch: branches[path]?.name,
                                      gitDirBytes: DiskFootprint.bytes(at: gitDir), worktreeCount: entries.count,
                                      linkedWorktreeCount: entries.filter { !$0.isMain }.count,
                                      prunableCount: entries.filter(\.isPrunable).count, appleDoublePackFiles: appleDouble))
        }
        return .init(now: now, threshold: staleDaysThreshold, roots: roots, repositories: repositories,
                     records: records, onlyReclaimable: onlyReclaimable, warnings: Array(scan.warnings))
    }
}

private extension CommandResult {
    var complete: Bool { reason == .exit && !outputMayBeIncomplete && !stdoutTruncated }
    var text: String? {
        guard complete, exitCode == 0 else { return nil }
        return String(data: stdout, encoding: .utf8)
    }
    var line: String? { text?.trimmingCharacters(in: .newlines) }
}

private struct GitDefaultBranch: Sendable {
    let name: String
    let ref: String
}

private struct WorktreeGit: Sendable {
    let runner: any CommandRunning
    let executable: String

    func run(_ path: String, _ args: [String]) async -> CommandResult {
        // Git status otherwise refreshes the index on disk. Ignore inherited GIT_DIR/GIT_WORK_TREE overrides.
        var environment = ProcessInfo.processInfo.environment.filter { ["PATH", "HOME", "XDG_CONFIG_HOME"].contains($0.key) }
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_NO_LAZY_FETCH"] = "1"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        return await runner.run(executable: executable, arguments: ["-C", path, "-c", "core.fsmonitor=false"] + args,
                                environment: environment)
    }

    func defaultBranch(in repo: String) async -> GitDefaultBranch? {
        if let remote = await run(repo, ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]).line,
           remote.hasPrefix("origin/") {
            let name = String(remote.dropFirst(7))
            let local = "refs/heads/" + name
            let hasLocal = await run(repo, ["show-ref", "--verify", "--quiet", local]).text != nil
            return .init(name: name, ref: hasLocal ? local : "refs/remotes/" + remote)
        }
        for name in ["main", "master"] {
            let ref = "refs/heads/" + name
            if await run(repo, ["show-ref", "--verify", "--quiet", ref]).text != nil { return .init(name: name, ref: ref) }
        }
        guard let name = await run(repo, ["symbolic-ref", "--short", "HEAD"]).line else { return nil }
        return .init(name: name, ref: "refs/heads/" + name)
    }

    func inspect(_ item: WorktreeCandidate, defaultBranch: GitDefaultBranch?, now: Date, threshold: Int) async -> WorktreeRecord {
        let path = item.path
        let reg = item.registration
        let info = fileInfo(path)
        let missing = info == nil && errno == ENOENT
        let type = info.map { $0.st_mode & S_IFMT }
        let symlink = type == S_IFLNK
        let target = symlink ? try? FileManager.default.destinationOfSymbolicLink(atPath: path) : nil
        let targetExists = symlink ? FileManager.default.fileExists(atPath: path) : nil
        let main = path == item.repo
        let prunable = reg?.prunable == true
        let locked = reg?.locked == true
        let directory = type == S_IFDIR
        let bytes = directory && !prunable ? DiskFootprint.bytes(at: path, excludingNames: main ? [".git"] : []) : 0

        var dirtyCount: Int?
        var merged: Bool?
        var unpushed: Bool?
        var upstreamCheckFailed = false
        var lastModified: Date?
        if directory, !prunable, reg?.bare != true,
           let repo = item.repo, let reg,
           main || WorktreeDiscovery.linkedRepository(path + "/.git") == repo {
            let status = await run(path, ["status", "--porcelain=v1", "--untracked-files=all", "--ignore-submodules=none"])
            if status.complete, status.exitCode == 0 { dirtyCount = status.stdout.split(separator: 10).count }
            if let head = reg.head {
                if let defaultBranch {
                    let ancestor = await run(repo, ["merge-base", "--is-ancestor", head, defaultBranch.ref])
                    if ancestor.complete, ancestor.exitCode == 0 || ancestor.exitCode == 1 { merged = ancestor.exitCode == 0 }
                }
                if let timestamp = await run(repo, ["show", "-s", "--format=%ct", head]).line.flatMap(TimeInterval.init),
                   let activity = newestEntry(in: path) {
                    lastModified = max(activity, Date(timeIntervalSince1970: timestamp))
                }
            }
            if reg.head == nil { lastModified = newestEntry(in: path) }
            if let branch = reg.branch {
                if let count = await run(path, ["rev-list", "--count", "@{u}..HEAD"]).line.flatMap(Int.init) {
                    unpushed = count > 0
                } else {
                    let upstream = await run(path, ["for-each-ref", "--format=%(upstream)", "refs/heads/" + branch])
                    upstreamCheckFailed = upstream.line != ""
                }
            }
        }
        let days = lastModified.map { max(0, Int(now.timeIntervalSince($0) / 86_400)) }
        var reasons = [String]()
        var safety = SafetyGrade.caution
        var command: String?
        if main || locked || targetExists == true {
            safety = .protected
            if main { reasons.append("Main repository worktree") }
            if locked { reasons.append("Locked by Git") }
            if targetExists == true { reasons.append("Symbolic link points to an existing target") }
        } else if symlink {
            reasons.append("Symbolic link target is missing, inaccessible or unmounted")
        } else if let repo = item.repo, prunable, missing {
            safety = .safe
            reasons.append("Git marks the missing worktree registration as prunable")
            command = "git -C " + quote(repo) + " worktree prune"
        } else if reg == nil {
            reasons.append("Main repository is missing or cannot confirm the worktree registration")
        } else if !directory || prunable {
            reasons.append("Worktree path or registration is inconsistent and needs inspection")
        } else {
            if let dirtyCount {
                reasons.append(dirtyCount == 0 ? "Clean working tree" : "\(dirtyCount) changed or untracked files")
            } else { reasons.append("Cannot read Git status") }
            if let merged, let defaultBranch {
                reasons.append(merged ? "Merged into \(defaultBranch.name)" : "HEAD is not merged into \(defaultBranch.name)")
            } else { reasons.append("Cannot verify merge into the default branch") }
            if unpushed == true { reasons.append("Branch has unpushed commits") }
            if upstreamCheckFailed { reasons.append("Cannot verify upstream commits") }
            if let days {
                reasons.append(days >= threshold ? "Inactive for \(days) days (threshold \(threshold))"
                               : "Active within the last \(threshold) days (\(days) days idle)")
            } else { reasons.append("Cannot determine last activity") }
            if let repo = item.repo, dirtyCount == 0, merged == true, unpushed != true, !upstreamCheckFailed,
               let days, days >= threshold {
                safety = .safe
                command = "git -C " + quote(repo) + " worktree remove " + quote(path)
            }
        }
        return .init(id: path, path: path, repoPath: item.repo,
                     repoName: item.repo.map { URL(fileURLWithPath: $0).lastPathComponent }, source: item.source,
                     isMain: main, isBare: reg?.bare == true, isLocked: locked, isPrunable: prunable,
                     isSymlink: symlink, symlinkTarget: target, symlinkTargetExists: targetExists,
                     branch: reg?.branch, headCommit: reg?.head, isDetached: reg?.detached == true,
                     isDirty: dirtyCount.map { $0 > 0 }, dirtyFileCount: dirtyCount, isMerged: merged,
                     hasUnpushedCommits: unpushed, sizeBytes: bytes,
                     lastModifiedAt: lastModified.map { SweepPkgJSON.timestamp($0) }, staleDays: days,
                     safety: safety, reasons: reasons, suggestedCommand: command)
    }

    private func newestEntry(in path: String) -> Date? {
        guard let names = try? directoryNames(at: path) else { return nil }
        var newest: Date?
        for name in names {
            guard let info = fileInfo(path + "/" + name) else { return nil }
            #if os(Linux)
            let mtime = info.st_mtim
            #else
            let mtime = info.st_mtimespec
            #endif
            let date = Date(timeIntervalSince1970: Double(mtime.tv_sec) + Double(mtime.tv_nsec) / 1e9)
            newest = max(newest ?? date, date)
        }
        return newest
    }

    private func quote(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
