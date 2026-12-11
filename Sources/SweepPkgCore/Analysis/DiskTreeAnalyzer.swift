import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

private struct Classification {
    let category: DiskCategory
    let safety: SafetyGrade
    static let general = Self(category: .general, safety: .protected)
}

// Bytes without a more specific classification inherit their nearest classified directory.
// Defer this part until its newest descendant mtime (and hence artifact grade) is known.
private struct Totals {
    var physical: Int64 = 0
    var logical: Int64 = 0
    var inherited: Int64 = 0
    var safe: Int64 = 0
    var caution: Int64 = 0
    var files = 0
    var dirs = 0
    var modified: Date?

    mutating func add(_ other: Self) {
        physical += other.physical
        logical += other.logical
        inherited += other.inherited
        safe += other.safe
        caution += other.caution
        files += other.files
        dirs += other.dirs
        if let date = other.modified { modified = max(modified ?? date, date) }
    }

    mutating func assign(_ grade: SafetyGrade) {
        if grade == .safe { safe += inherited }
        if grade == .caution { caution += inherited }
        inherited = 0
    }
}

private struct MeasuredNode {
    let name: String
    let path: String
    let directory: Bool
    var symlink = false
    var fileKind: DiskFileKind?
    var classification: Classification?
    var totals = Totals()
    var collapsedCount: Int?
    var children: [Self]?

    func document(inheriting parent: Classification) -> DiskTreeNode {
        let owner = classification ?? parent
        var count = totals
        count.assign(owner.safety)
        return .init(name: name, path: path, isDirectory: directory, isSymlink: symlink,
                     isCollapsedOther: collapsedCount.map { _ in true }, collapsedCount: collapsedCount,
                     category: owner.category, fileKind: owner.category == .general ? fileKind : nil, safety: owner.safety,
                     physicalBytes: count.physical, logicalBytes: count.logical, reclaimableBytes: count.safe,
                     cautionBytes: count.caution, fileCount: count.files, dirCount: count.dirs,
                     lastModifiedAt: count.modified.map(SweepPkgJSON.timestamp),
                     children: children?.map { $0.document(inheriting: owner) })
    }
}

public struct DiskTreeAnalyzer: Sendable {
    let homeDirectory: String
    let platform: CachePlatform

    public init(homeDirectory: String = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory(),
                platform: CachePlatform = .current) {
        self.homeDirectory = homeDirectory
        self.platform = platform
    }

    public func analyze(targetPath: String = ".", maxDepth: Int = 3, topChildren: Int = 12, minPercent: Double = 0.5,
                        staleDaysThreshold: Int = 14, now: Date = Date()) throws -> DiskTreeDocument {
        precondition(maxDepth >= 0 && topChildren > 0 && (0...100).contains(minPercent) && staleDaysThreshold >= 0)
        let path = entryPath(targetPath)
        guard let info = fileInfo(path) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path])
        }
        let catalog = CacheCatalog(homeDirectory: homeDirectory, platform: platform)
        var scan = TreeScan(cacheRules: Dictionary(uniqueKeysWithValues: catalog.rules.map { ($0.path, $0) }),
                            topChildren: topChildren, minPercent: minPercent, threshold: staleDaysThreshold, now: now)
        let markers = info.st_mode & S_IFMT == S_IFDIR ? try ArtifactCatalog.parentMarkers(for: path) : []
        var measured = scan.visit(path, name: (path as NSString).lastPathComponent, info: info,
                                  parentMarkers: markers, levels: maxDepth)
        if measured.classification == nil {
            let enclosingCache = catalog.rules.first { containsPath($0.path, path) && $0.path != path }
            let owner = enclosingCache.map { Classification(category: $0.category, safety: $0.safety) } ?? .general
            scan.attribute(&measured, to: owner)
        }
        let root = measured.document(inheriting: .general)
        let summary = DiskTreeSummary(totalPhysicalBytes: root.physicalBytes, totalLogicalBytes: root.logicalBytes,
                                      reclaimableBytes: root.reclaimableBytes, cautionBytes: root.cautionBytes,
                                      fileCount: root.fileCount, dirCount: root.dirCount)
        let summaries: [DiskCategorySummary] = scan.groups.map { category, totals in
            DiskCategorySummary(category: category, physicalBytes: totals.physical,
                                sharePercent: root.physicalBytes == 0 ? 0 : 100 * Double(totals.physical) / Double(root.physicalBytes),
                                reclaimableBytes: totals.safe, cautionBytes: totals.caution)
        }
        let categories = summaries.sorted {
            if $0.physicalBytes != $1.physicalBytes { return $0.physicalBytes > $1.physicalBytes }
            return $0.category.rawValue < $1.category.rawValue
        }
        return .init(generatedAt: SweepPkgJSON.timestamp(now), targetPath: path, maxDepth: maxDepth, topChildren: topChildren,
                     minPercent: minPercent, summary: summary, byCategory: categories, root: root, warnings: scan.warnings.sorted())
    }
}

private struct TreeScan {
    let cacheRules: [String: CacheRule]
    let topChildren: Int
    let minPercent: Double
    let threshold: Int
    let now: Date
    var seen = Set<FileIdentity>()
    var groups = [DiskCategory: Totals]()
    var warnings = [String]()

    private struct Frame {
        var node: MeasuredNode
        var remaining = [String]()
        var markers = Set<String>()
        var children = [MeasuredNode]()
        var linkedWorktree = false
        let parentMarkers: Set<String>
        let levels: Int
        let warningCount: Int
    }

    mutating func visit(_ path: String, name: String, info: stat, parentMarkers: Set<String>, levels: Int) -> MeasuredNode {
        var frame = begin(path, name: name, info: info, markers: parentMarkers, levels: levels)
        var parents = [Frame]()
        while true {
            if let child = frame.remaining.popLast() {
                let childPath = (frame.node.path as NSString).appendingPathComponent(child)
                guard let childInfo = fileInfo(childPath) else {
                    warnings.append("Cannot inspect: " + childPath)
                    continue
                }
                if child == ".git", childInfo.st_mode & S_IFMT == S_IFREG { frame.linkedWorktree = true }
                parents.append(frame)
                frame = begin(childPath, name: child, info: childInfo, markers: frame.markers, levels: max(0, frame.levels - 1))
            } else {
                let finished = finish(frame)
                if parents.isEmpty { return finished }
                frame = parents.removeLast()
                frame.node.totals.add(finished.totals)
                if frame.levels > 0 { frame.children.append(finished) }
            }
        }
    }

    private mutating func begin(_ path: String, name: String, info: stat, markers: Set<String>, levels: Int) -> Frame {
        let type = info.st_mode & S_IFMT
        var node = MeasuredNode(name: name, path: path, directory: type == S_IFDIR, symlink: type == S_IFLNK)
        node.totals.modified = modificationDate(info)
        if type == S_IFREG || (node.directory && name.lowercased().hasSuffix(".app")) {
            node.fileKind = DiskFileKind.classify(name: name)
        }
        var frame = Frame(node: node, parentMarkers: markers, levels: levels, warningCount: warnings.count)
        guard seen.insert(FileIdentity(info)).inserted else { return frame }
        let bytes = Int64(info.st_blocks) * 512
        frame.node.totals.physical = bytes
        frame.node.totals.inherited = bytes
        frame.node.totals.logical = Int64(info.st_size)
        frame.node.totals.dirs = node.directory ? 1 : 0
        frame.node.totals.files = node.directory ? 0 : 1
        if node.directory {
            do {
                // Visit in bytewise pathname order so hardlink ownership is reproducible.
                let names = try directoryNames(at: path)
                frame.remaining = names.sorted { $1.utf8.lexicographicallyPrecedes($0.utf8) }
                frame.markers = ArtifactCatalog.projectMarkers(in: path, names: names)
            } catch { warnings.append("Cannot read directory: " + path) }
        }
        return frame
    }

    private mutating func finish(_ frame: Frame) -> MeasuredNode {
        var node = frame.node
        guard node.directory else { return node }
        if frame.levels > 0 { node.children = fold(frame.children, parent: node) }
        if let cache = cacheRules[node.path] {
            attribute(&node, to: .init(category: cache.category, safety: cache.safety))
        } else if node.name == ".git" {
            attribute(&node, to: .init(category: .gitObject, safety: .protected))
        } else if frame.linkedWorktree {
            attribute(&node, to: .init(category: .gitWorktree, safety: .caution))
        } else if let (rule, marker) = ArtifactCatalog.match(name: node.name, path: node.path, markers: frame.parentMarkers),
                  let date = node.totals.modified {
            let days = max(0, Int(now.timeIntervalSince(date) / 86_400))
            let grade = rule.assessment(marker: marker, projectMarkers: frame.parentMarkers, days: days, threshold: threshold,
                                        complete: warnings.count == frame.warningCount).grade
            attribute(&node, to: .init(category: .buildArtifact, safety: grade))
        } else if ["Cellar", "Caskroom", "site-packages", "node_modules"].contains(node.name) {
            attribute(&node, to: .init(category: .package, safety: .protected))
        }
        return node
    }

    mutating func attribute(_ node: inout MeasuredNode, to owner: Classification) {
        let bytes = node.totals.inherited
        var own = Totals(physical: bytes, inherited: bytes)
        own.assign(owner.safety)
        groups[owner.category, default: Totals()].add(own)
        node.totals.assign(owner.safety)
        node.classification = owner
    }

    func fold(_ children: [MeasuredNode], parent: MeasuredNode) -> [MeasuredNode] {
        let ordered = children.sorted {
            if $0.totals.physical != $1.totals.physical { return $0.totals.physical > $1.totals.physical }
            return $0.name.utf8.lexicographicallyPrecedes($1.name.utf8)
        }
        let kept = ordered.prefix(topChildren).prefix { node in
            if minPercent == 0 { return true }
            guard parent.totals.physical > 0 else { return false }
            return 100 * Double(node.totals.physical) / Double(parent.totals.physical) >= minPercent
        }
        let rest = ordered.dropFirst(kept.count)
        guard !rest.isEmpty else { return Array(kept) }
        let name = "\(rest.count) other items"
        // The synthetic node has no corresponding filesystem path.
        var other = MeasuredNode(name: name, path: parent.path, directory: false, collapsedCount: rest.count)
        for node in rest { other.totals.add(node.totals) }
        return Array(kept) + [other]
    }
}
