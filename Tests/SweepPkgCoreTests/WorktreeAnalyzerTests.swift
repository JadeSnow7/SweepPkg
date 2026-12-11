import Foundation
@testable import SweepPkgCore
import Testing

private struct GitFixture {
    let root: URL
    let git: String
    var repo: URL { root.appendingPathComponent("main repo's files") }
    var analyzer: WorktreeAnalyzer { .init(gitPath: git, homeDirectory: root.appendingPathComponent("home").path) }

    init() async throws {
        git = try #require(ToolLocator.find("git")?.path)
        root = URL(fileURLWithPath: try #require(canonicalPath(FileManager.default.temporaryDirectory.path))).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try await run("init", "-b", "main")
        try await run("commit", "--allow-empty", "-m", "initial")
    }

    @discardableResult
    func run(_ args: String..., at path: URL? = nil) async throws -> String {
        let result = await ProcessRunner(config: .testing).run(
            executable: git, arguments: ["-C", (path ?? repo).path] + args,
            environment: ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "Fixture",
                          "GIT_AUTHOR_EMAIL": "fixture@example.test", "GIT_COMMITTER_NAME": "Fixture",
                          "GIT_COMMITTER_EMAIL": "fixture@example.test"])
        try #require(result.exitCode == 0, "\(args): \(String(decoding: result.stderr, as: UTF8.self))")
        return String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    func linked(_ name: String, in directory: URL? = nil) async throws -> URL {
        let path = (directory ?? root).appendingPathComponent(name)
        try await run("worktree", "add", "-b", name, path.path)
        return path
    }
}

private extension WorktreesDocument {
    func record(_ url: URL) throws -> WorktreeRecord { try #require(worktrees.first { $0.path == url.path }) }
}

struct WorktreeAnalyzerTests {
    @Test func registeredTreesAndFullSummary() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let clean = try await f.linked("clean")
        let dirty = try await f.linked("dirty")
        let locked = try await f.linked("locked")
        let pruned = try await f.linked("pruned")
        try await f.run("worktree", "lock", "--reason", "active session", locked.path)
        try FileManager.default.removeItem(at: pruned)
        try await f.run("config", "status.showUntrackedFiles", "no")
        try Data([1]).write(to: dirty.appendingPathComponent("new file"))
        let pack = f.repo.appendingPathComponent(".git/objects/pack")
        try Data([1]).write(to: pack.appendingPathComponent("._index"))
        try FileManager.default.createDirectory(at: pack.appendingPathComponent("._directory"), withIntermediateDirectories: false)

        let now = Date().addingTimeInterval(30 * 86_400)
        let doc = await f.analyzer.analyze(roots: [f.repo.path], includeAIRoots: false, maxDepth: 0, now: now)
        let repo = try #require(doc.repositories.first)
        #expect(doc.warnings.isEmpty && repo.defaultBranch == "main")
        #expect(repo.worktreeCount == 5 && repo.linkedWorktreeCount == 4 && repo.prunableCount == 1)
        #expect(repo.appleDoublePackFiles == 1 && repo.gitDirBytes > 0)
        let main = try doc.record(f.repo)
        #expect(main.isMain && main.safety == .protected && main.suggestedCommand == nil)
        #expect(main.sizeBytes + repo.gitDirBytes == DiskFootprint.bytes(at: f.repo.path))
        let old = try doc.record(clean)
        #expect(old.safety == .safe && old.isDirty == false && old.isMerged == true && old.hasUnpushedCommits == nil)
        #expect(old.source == .registered && old.staleDays == 30 && old.lastModifiedAt != nil)
        let quotedRepo = "'" + f.repo.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        #expect(old.suggestedCommand == "git -C " + quotedRepo + " worktree remove '" + clean.path + "'")
        let changed = try doc.record(dirty)
        #expect(changed.safety == .caution && changed.isDirty == true && changed.dirtyFileCount == 1)
        #expect(changed.suggestedCommand == nil)
        let lock = try doc.record(locked)
        #expect(lock.isLocked && lock.safety == .protected)
        let missing = try doc.record(pruned)
        #expect(missing.isPrunable && missing.safety == .safe && missing.sizeBytes == 0)
        #expect(missing.suggestedCommand == "git -C " + quotedRepo + " worktree prune")
        #expect(doc.worktrees.map(\.safety) == [.safe, .safe, .caution, .protected, .protected])
        let filtered = await f.analyzer.analyze(roots: [f.repo.path], includeAIRoots: false,
                                                maxDepth: 0, onlyReclaimable: true, now: now)
        #expect(filtered.summary.worktreeCount == 5 && filtered.summary.protectedCount == 2)
        #expect(filtered.summary.totalWorktreeBytes == doc.summary.totalWorktreeBytes)
        #expect(filtered.worktrees.map(\.path) == doc.worktrees.filter { $0.safety != .protected }.map(\.path))

        let fresh = await f.analyzer.analyze(roots: [clean.path], includeAIRoots: false, maxDepth: 0)
        let current = try fresh.record(clean)
        #expect(current.safety == .caution && current.staleDays == 0)
        #expect(current.reasons.contains { $0.contains("Active within") })
    }

    @Test func unmergedDetachedAndUpstream() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let feature = try await f.linked("feature")
        try await f.run("commit", "--allow-empty", "-m", "feature", at: feature)
        let detached = f.root.appendingPathComponent("unmerged detached")
        try await f.run("worktree", "add", "--detach", detached.path, "feature")
        try await f.run("branch", "previous")
        try await f.run("commit", "--allow-empty", "-m", "next main")
        let ahead = try await f.linked("ahead")
        try await f.run("branch", "--set-upstream-to=previous", "ahead")
        let doc = await f.analyzer.analyze(roots: [f.repo.path], includeAIRoots: false, staleDaysThreshold: 0)
        for path in [feature, detached] {
            let record = try doc.record(path)
            #expect(record.isMerged == false && record.safety == .caution)
        }
        let head = try doc.record(detached)
        #expect(head.isDetached && head.branch == nil && head.hasUnpushedCommits == nil)
        let record = try doc.record(ahead)
        #expect(record.isMerged == true && record.hasUnpushedCommits == true && record.safety == .caution)
    }

    @Test func symlinksAIRootsAndOrphan() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let ai = f.root.appendingPathComponent("home/.codex/worktrees")
        let fm = FileManager.default
        try fm.createDirectory(at: ai, withIntermediateDirectories: true)
        let actual = try await f.linked("actual", in: ai)
        let valid = ai.appendingPathComponent("alias")
        let broken = ai.appendingPathComponent("offline")
        let orphan = ai.appendingPathComponent("orphan")
        try fm.createSymbolicLink(atPath: valid.path, withDestinationPath: "actual")
        try fm.createSymbolicLink(atPath: broken.path, withDestinationPath: "/offline/missing")
        try fm.createDirectory(at: orphan, withIntermediateDirectories: false)
        try "gitdir: ../../missing/.git/worktrees/orphan\n".write(to: orphan.appendingPathComponent(".git"), atomically: false, encoding: .utf8)
        // A broken symlink also occupying a prunable registration must never get a prune suggestion.
        let replaced = try await f.linked("replaced", in: ai)
        try fm.removeItem(at: replaced)
        try fm.createSymbolicLink(atPath: replaced.path, withDestinationPath: "absent")
        let isolated = f.root.appendingPathComponent("workspace")
        try fm.createDirectory(at: isolated, withIntermediateDirectories: false)
        let doc = await f.analyzer.analyze(roots: [isolated.path], staleDaysThreshold: 0)
        #expect(doc.scannedRoots.contains(ai.path) && doc.repositories.count == 1)
        let alias = try doc.record(valid)
        #expect(alias.isSymlink && alias.symlinkTarget == "actual" && alias.symlinkTargetExists == true)
        #expect(alias.safety == .protected && alias.source == .codex && alias.sizeBytes == 0)
        for path in [broken, replaced] {
            let link = try doc.record(path)
            #expect(link.isSymlink && link.symlinkTargetExists == false)
            #expect(link.safety == .caution && link.suggestedCommand == nil && link.sizeBytes == 0)
        }
        let local = try doc.record(actual)
        #expect(local.source == .codex && local.repoPath == f.repo.path)
        let lost = try doc.record(orphan)
        #expect(lost.safety == .caution && lost.isDirty == nil)
        let excluded = await f.analyzer.analyze(roots: [isolated.path], includeAIRoots: false)
        #expect(excluded.worktrees.isEmpty && excluded.scannedRoots == [isolated.path])
    }

    @Test func statusFailureAndReusedRegistrationStayCaution() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let corrupt = try await f.linked("corrupt")
        let index = f.repo.appendingPathComponent(".git/worktrees/corrupt/index")
        try Data("invalid Git index".utf8).write(to: index)
        let replaced = try await f.linked("reused")
        try FileManager.default.removeItem(at: replaced)
        try FileManager.default.createDirectory(at: replaced, withIntermediateDirectories: false)
        try await f.run("init", "-b", "unrelated", at: replaced)
        let doc = await f.analyzer.analyze(roots: [f.repo.path], includeAIRoots: false, maxDepth: 0, staleDaysThreshold: 0)
        for path in [corrupt, replaced] {
            let record = try doc.record(path)
            #expect(record.safety == .caution && record.isDirty == nil && record.suggestedCommand == nil)
        }
        #expect(try doc.record(corrupt).reasons.contains("Cannot read Git status"))
    }

    @Test func remoteDefaultAndCommitActivity() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let linked = try await f.linked("linked")
        try await f.run("update-ref", "refs/remotes/origin/trunk", "HEAD")
        try await f.run("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
        let old = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: linked.appendingPathComponent(".git").path)
        let doc = await f.analyzer.analyze(roots: [linked.path], includeAIRoots: false, maxDepth: 0)
        let record = try doc.record(linked)
        #expect(doc.repositories.first?.defaultBranch == "trunk")
        #expect(record.isMerged == true && record.staleDays == 0 && record.safety == .caution)
    }

    @Test func depthRelativeGitdirAndMissingGit() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let scan = f.root.appendingPathComponent("workspace")
        let nested = scan.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let linked = try await f.linked("relative", in: nested)
        try "gitdir: ../../../main repo's files/.git/worktrees/relative\n".write(to: linked.appendingPathComponent(".git"), atomically: false, encoding: .utf8)
        let hidden = scan.appendingPathComponent("node_modules/ignored")
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try await f.run("init", "-b", "ignored", at: hidden)
        let shallow = await f.analyzer.analyze(roots: [scan.path], includeAIRoots: false, maxDepth: 1)
        #expect(shallow.repositories.isEmpty && shallow.worktrees.isEmpty)
        let deep = await f.analyzer.analyze(roots: [scan.path, linked.path], includeAIRoots: false, maxDepth: 2)
        #expect(deep.worktrees.count == 2 && deep.repositories.count == 1)
        #expect(try deep.record(linked).isDirty == false)
        let absent = await WorktreeAnalyzer(gitPath: nil).analyze(roots: [f.repo.path], includeAIRoots: false)
        #expect(absent.worktrees.isEmpty && absent.repositories.isEmpty && absent.warnings.count == 1)
    }
}
