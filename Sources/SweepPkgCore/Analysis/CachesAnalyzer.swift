import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct CachesAnalyzer: Sendable {
    let homeDirectory: String
    let platform: CachePlatform

    public init(homeDirectory: String = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory(),
                platform: CachePlatform = .current) {
        self.homeDirectory = homeDirectory
        self.platform = platform
    }

    public func analyze(categoryFilter: CacheFilter = .all, includeMissing: Bool = false, now: Date = Date()) -> CachesDocument {
        let catalog = CacheCatalog(homeDirectory: homeDirectory, platform: platform)
        var entries = [CacheEntry]()
        var warnings = Set<String>()
        var seen = Set<FileIdentity>()
        var groups = [DiskCategory: CacheCategorySummary]()
        // A hardlink shared with user data must never increase the safe total.
        let rules = catalog.rules.sorted {
            $0.safety == $1.safety ? $0.path < $1.path : $0.safety.priority > $1.safety.priority
        }
        for rule in rules where categoryFilter == .all || categoryFilter.rawValue == rule.category.rawValue {
            var footprint = DiskFootprint()
            let exists = measure(rule.path, within: catalog.home, footprint: &footprint, warnings: &warnings)
            let size = footprint.physicalBytes
            guard includeMissing || size > 0 else { continue }
            entries.append(.init(id: rule.path, name: rule.name, ecosystem: rule.ecosystem, category: rule.category,
                                 path: rule.path, exists: exists, sizeBytes: size, fileCount: footprint.fileCount,
                                 lastModifiedAt: footprint.lastModified.map(SweepPkgJSON.timestamp), safety: rule.safety,
                                 reasons: rule.reasons, suggestedCommand: rule.suggestedCommand))
            let unique = footprint.files.reduce(Int64(0)) { total, file in
                total + (seen.insert(file.key).inserted ? file.value : 0)
            }
            var group = groups[rule.category] ?? .init(category: rule.category)
            group.count += 1
            group.totalBytes += unique
            if rule.safety == .safe { group.safeBytes += unique } else { group.cautionBytes += unique }
            groups[rule.category] = group
        }
        entries.sort {
            if $0.safety != $1.safety { return $0.safety.priority < $1.safety.priority }
            return $0.sizeBytes == $1.sizeBytes ? $0.path < $1.path : $0.sizeBytes > $1.sizeBytes
        }
        let safe = entries.filter { $0.safety == .safe }.count
        let categories = groups.values.sorted { $0.category.rawValue < $1.category.rawValue }
        let safeBytes = categories.reduce(0) { $0 + $1.safeBytes }
        let cautionBytes = categories.reduce(0) { $0 + $1.cautionBytes }
        return .init(generatedAt: SweepPkgJSON.timestamp(now), categoryFilter: categoryFilter,
                     summary: .init(entryCount: entries.count, totalBytes: safeBytes + cautionBytes, safeCount: safe,
                                    safeBytes: safeBytes, cautionCount: entries.count - safe, cautionBytes: cautionBytes),
                     byCategory: categories, entries: entries, warnings: warnings.sorted())
    }

    // lstat on the final component alone would silently follow a redirected .cache or .codex parent.
    private func measure(_ path: String, within home: String, footprint: inout DiskFootprint,
                         warnings: inout Set<String>) -> Bool {
        var current = home
        for component in path.dropFirst(home.count).split(separator: "/") {
            current = (current as NSString).appendingPathComponent(String(component))
            guard let info = fileInfo(current) else {
                if errno != ENOENT { warnings.insert("Cannot inspect: " + current) }
                return false
            }
            guard info.st_mode & S_IFMT == S_IFDIR else {
                warnings.insert("Skipped non-directory: " + current)
                return current == path
            }
        }
        footprint.walk(path)
        if footprint.estimated { warnings.insert("Incomplete measurement: " + path) }
        return true
    }
}
