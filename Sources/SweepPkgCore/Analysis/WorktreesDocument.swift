import Foundation

public enum SafetyGrade: String, Codable, Sendable {
    case safe, caution, protected

    var priority: Int {
        switch self {
        case .safe: 0
        case .caution: 1
        case .protected: 2
        }
    }
}

public enum WorktreeSource: String, Codable, Sendable {
    case workspace, t3, codex, cursor, registered
}

public struct WorktreeRepository: Encodable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let gitDir: String
    public let defaultBranch: String?
    public let gitDirBytes: Int64
    public let worktreeCount: Int
    public let linkedWorktreeCount: Int
    public let prunableCount: Int
    public let appleDoublePackFiles: Int
}

public struct WorktreeRecord: Encodable, Sendable {
    public let id: String
    public let path: String
    public let repoPath: String?
    public let repoName: String?
    public let source: WorktreeSource
    public let isMain: Bool
    public let isBare: Bool
    public let isLocked: Bool
    public let isPrunable: Bool
    public let isSymlink: Bool
    public let symlinkTarget: String?
    public let symlinkTargetExists: Bool?
    public let branch: String?
    public let headCommit: String?
    public let isDetached: Bool
    public let isDirty: Bool?
    public let dirtyFileCount: Int?
    public let isMerged: Bool?
    public let hasUnpushedCommits: Bool?
    public let sizeBytes: Int64
    public let lastModifiedAt: String?
    public let staleDays: Int?
    public let safety: SafetyGrade
    public let reasons: [String]
    public let suggestedCommand: String?
}

public struct WorktreesSummary: Encodable, Sendable {
    public let repositoryCount: Int
    public let worktreeCount: Int
    public let linkedWorktreeCount: Int
    public let prunableCount: Int
    public let safeCount: Int
    public let cautionCount: Int
    public let protectedCount: Int
    public let totalWorktreeBytes: Int64
    public let safeBytes: Int64
    public let cautionBytes: Int64
    public let totalGitDirBytes: Int64
}

public struct WorktreesDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "worktrees"
    public let generatedAt: String
    public let tool = ToolInfo()
    public let staleDaysThreshold: Int
    public let scannedRoots: [String]
    public let summary: WorktreesSummary
    public let repositories: [WorktreeRepository]
    public let worktrees: [WorktreeRecord]
    public let warnings: [String]

    init(now: Date, threshold: Int, roots: [String], repositories: [WorktreeRepository],
         records: [WorktreeRecord], onlyReclaimable: Bool, warnings: [String]) {
        generatedAt = SweepPkgJSON.timestamp(now)
        staleDaysThreshold = threshold
        scannedRoots = roots
        self.warnings = warnings.sorted()
        self.repositories = repositories.sorted {
            $0.gitDirBytes == $1.gitDirBytes ? $0.path < $1.path : $0.gitDirBytes > $1.gitDirBytes
        }
        let safe = records.filter { $0.safety == .safe }
        let caution = records.filter { $0.safety == .caution }
        summary = .init(repositoryCount: repositories.count, worktreeCount: records.count,
                        linkedWorktreeCount: records.filter { !$0.isMain }.count,
                        prunableCount: records.filter(\.isPrunable).count, safeCount: safe.count,
                        cautionCount: caution.count, protectedCount: records.count - safe.count - caution.count,
                        totalWorktreeBytes: records.reduce(0) { $0 + $1.sizeBytes },
                        safeBytes: safe.reduce(0) { $0 + $1.sizeBytes },
                        cautionBytes: caution.reduce(0) { $0 + $1.sizeBytes },
                        totalGitDirBytes: repositories.reduce(0) { $0 + $1.gitDirBytes })
        worktrees = records.filter { !onlyReclaimable || $0.safety != .protected }.sorted {
            if $0.safety != $1.safety { return $0.safety.priority < $1.safety.priority }
            return $0.sizeBytes == $1.sizeBytes ? $0.path < $1.path : $0.sizeBytes > $1.sizeBytes
        }
    }
}
