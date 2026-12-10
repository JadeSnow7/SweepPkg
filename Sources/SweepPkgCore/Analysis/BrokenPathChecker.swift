import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct PathIssue: Encodable, Equatable, Sendable {
    public enum Kind: String, Encodable, Sendable {
        case brokenSymlink = "broken_symlink"
        case missingInstallPath = "missing_install_path"
        case missingExecutable = "missing_executable"
        case missingRootPath = "missing_root_path"
    }

    public let issue: Kind
    public let provider: String
    public let environment: String?
    public let name: String?
    public let version: String?
    public let instanceId: String?
    public let path: String
}

public struct DoctorSummary: Encodable, Equatable, Sendable {
    public let checkedPackages: Int
    public let checkedEnvironments: Int
    public let issueCount: Int
}

public enum BrokenPathChecker {
    public static func check(results: [PackageScanResult]) -> (summary: DoctorSummary, issues: [PathIssue]) {
        check(providers: results.map(ProviderScanRecord.init))
    }

    public static func check(snapshot: SnapshotDocument) -> (summary: DoctorSummary, issues: [PathIssue]) {
        check(providers: snapshot.providers)
    }

    private static func check(providers: [ProviderScanRecord]) -> (DoctorSummary, [PathIssue]) {
        var checkedPackages = 0
        var checkedEnvironments = 0
        var issues = [PathIssue]()

        for provider in providers {
            func inspect(_ path: String, missing: PathIssue.Kind, environment: String?, package: PackageRecord? = nil) {
                guard let issue = classify(path, missing: missing) else { return }
                issues.append(PathIssue(
                    issue: issue, provider: provider.id, environment: environment, name: package?.name,
                    version: package?.version, instanceId: package?.instanceId, path: path
                ))
            }

            if let environments = provider.environments {
                checkedEnvironments += environments.count
                for env in environments {
                    inspect(env.executablePath, missing: .missingExecutable, environment: env.id)
                    if let root = env.rootPath, !root.isEmpty {
                        inspect(root, missing: .missingRootPath, environment: env.id)
                    }
                }
            } else if provider.status == .ok, let executable = provider.executablePath {
                // A v1 snapshot records the environment executable on the provider itself.
                checkedEnvironments += 1
                inspect(executable, missing: .missingExecutable, environment: nil)
            }

            checkedPackages += provider.packages.count
            for package in provider.packages {
                if let path = package.installPath, !path.isEmpty {
                    inspect(path, missing: .missingInstallPath, environment: package.environmentId, package: package)
                }
            }
        }
        let summary = DoctorSummary(checkedPackages: checkedPackages, checkedEnvironments: checkedEnvironments, issueCount: issues.count)
        return (summary, issues)
    }

    private static func classify(_ path: String, missing: PathIssue.Kind) -> PathIssue.Kind? {
        var entry = stat()
        // Snapshot strings can contain NUL, which POSIX would silently truncate.
        guard !path.utf8.contains(0), lstat(path, &entry) == 0 else { return missing }
        if (entry.st_mode & S_IFMT) == S_IFLNK, stat(path, &entry) != 0 {
            return .brokenSymlink
        }
        if missing == .missingExecutable,
           (entry.st_mode & S_IFMT) != S_IFREG || !FileManager.default.isExecutableFile(atPath: path) {
            return .missingExecutable
        }
        return nil
    }
}

public struct DoctorDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "doctor"
    public let generatedAt: String
    public let tool: ToolInfo
    public let source: String
    public let snapshotFile: String?
    public let summary: DoctorSummary
    public let issues: [PathIssue]

    public init(results: [PackageScanResult], generatedAt: String = SweepPkgJSON.timestamp(), tool: ToolInfo = ToolInfo()) {
        self.generatedAt = generatedAt
        self.tool = tool
        source = "live"
        snapshotFile = nil
        (summary, issues) = BrokenPathChecker.check(results: results)
    }

    public init(snapshot: SnapshotDocument, snapshotFile: String, generatedAt: String = SweepPkgJSON.timestamp(), tool: ToolInfo = ToolInfo()) {
        self.generatedAt = generatedAt
        self.tool = tool
        source = "snapshot"
        self.snapshotFile = snapshotFile
        (summary, issues) = BrokenPathChecker.check(snapshot: snapshot)
    }
}
