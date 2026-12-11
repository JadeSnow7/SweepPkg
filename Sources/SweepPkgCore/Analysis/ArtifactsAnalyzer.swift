import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct ArtifactsAnalyzer: Sendable {
    public init() {}

    public func analyze(roots: [String] = [], maxDepth: Int = 4, staleDaysThreshold: Int = 14,
                        minBytes: Int64 = 0, onlyReclaimable: Bool = false, now: Date = Date()) -> ArtifactsDocument {
        let paths = Set((roots.isEmpty ? ["."] : roots).map(entryPath)).sorted()
        var records = [ArtifactRecord]()
        var matched = Set<String>()
        var visited = [String: Int]()
        var warnings = Set<String>()

        var pending = [(path: String, depth: Int, markers: Set<String>)]()
        func visit(_ path: String, depth: Int, markers: Set<String>) {
            guard let info = fileInfo(path) else {
                warnings.insert("Cannot inspect: " + path)
                return
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { return }
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let name = url.lastPathComponent
            guard name != ".git" else { return }
            guard depth > visited[path, default: -1], !matched.contains(path) else { return }
            visited[path] = depth
            if let (rule, marker) = ArtifactCatalog.match(name: name, path: path, markers: markers) {
                matched.insert(path)
                var footprint = DiskFootprint()
                footprint.walk(path)
                if footprint.estimated { warnings.insert("Incomplete measurement: " + path) }
                let size = footprint.physicalBytes
                guard size >= minBytes else { return }
                let date = footprint.lastModified ?? modificationDate(info)
                let days = max(0, Int(now.timeIntervalSince(date) / 86_400))
                let assessment = rule.assessment(marker: marker, projectMarkers: markers, days: days,
                                                 threshold: staleDaysThreshold, complete: !footprint.estimated)
                let project = url.deletingLastPathComponent()
                records.append(.init(id: path, kind: rule.kind, displayName: rule.displayName,
                                     projectPath: project.path, projectName: project.lastPathComponent, path: path,
                                     sizeBytes: size, fileCount: footprint.fileCount, lastModifiedAt: SweepPkgJSON.timestamp(date),
                                     staleDays: days, safety: assessment.grade, reasons: assessment.reasons,
                                     suggestedCommand: rule.command(path: path, project: project.path)))
                return
            }
            guard depth > 0 else { return }
            do {
                let names = try directoryNames(at: path)
                let markers = ArtifactCatalog.projectMarkers(in: path, names: names)
                for child in names where child != ".git" {
                    pending.append(((path as NSString).appendingPathComponent(child), depth - 1, markers))
                }
            } catch { warnings.insert("Cannot read directory: " + path) }
        }

        for root in paths {
            guard !matched.contains(where: { containsPath($0, root) }) else { continue }
            guard let info = fileInfo(root), info.st_mode & S_IFMT == S_IFDIR else {
                warnings.insert("Not a readable directory: " + root)
                continue
            }
            do {
                pending.append((root, maxDepth, try ArtifactCatalog.parentMarkers(for: root)))
                while let next = pending.popLast() { visit(next.path, depth: next.depth, markers: next.markers) }
            } catch { warnings.insert("Cannot inspect project for: " + root) }
        }
        let safe = records.filter { $0.safety == .safe }
        let safeBytes = safe.reduce(0) { $0 + $1.sizeBytes }
        let totalBytes = records.reduce(0) { $0 + $1.sizeBytes }
        let summary = ArtifactsSummary(artifactCount: records.count, projectCount: Set(records.map(\.projectPath)).count,
                                       totalBytes: totalBytes, safeCount: safe.count, safeBytes: safeBytes,
                                       cautionCount: records.count - safe.count, cautionBytes: totalBytes - safeBytes)
        let groups = Dictionary(grouping: records, by: \.kind)
        let summaries: [ArtifactKindSummary] = groups.map { kind, group in
            ArtifactKindSummary(kind: kind, displayName: group[0].displayName, count: group.count,
                                totalBytes: group.reduce(0) { $0 + $1.sizeBytes })
        }
        let byKind = summaries.sorted { $0.totalBytes == $1.totalBytes ? $0.kind < $1.kind : $0.totalBytes > $1.totalBytes }
        let visible = records.filter { !onlyReclaimable || $0.safety != .protected }.sorted {
            if $0.safety != $1.safety { return $0.safety.priority < $1.safety.priority }
            return $0.sizeBytes == $1.sizeBytes ? $0.path < $1.path : $0.sizeBytes > $1.sizeBytes
        }
        return .init(generatedAt: SweepPkgJSON.timestamp(now), scannedRoots: paths, staleDaysThreshold: staleDaysThreshold,
                     minBytes: minBytes, summary: summary, byKind: byKind, artifacts: visible, warnings: warnings.sorted())
    }
}
