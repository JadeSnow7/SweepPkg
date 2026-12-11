import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

struct FileIdentity: Hashable, Sendable {
    let dev: UInt64
    let ino: UInt64
}

private typealias Files = [FileIdentity: Int64]

private struct Footprint: Sendable {
    var files = Files()
    var estimated = false

    mutating func add(_ info: stat) {
        let id = FileIdentity(dev: UInt64(truncatingIfNeeded: info.st_dev), ino: UInt64(truncatingIfNeeded: info.st_ino))
        files[id] = Int64(info.st_blocks) * 512
    }

    mutating func walk(_ root: String) {
        // POSIX follows a final symlink when its path has a trailing slash, even in lstat.
        var start = root[...]
        while start.count > 1 && start.last == "/" { start.removeLast() }
        var pending = [String(start)]
        while let path = pending.popLast() {
            guard let info = fileInfo(path) else { continue }
            add(info)
            guard info.st_mode & S_IFMT == S_IFDIR else { continue }
            guard let directory = opendir(path) else {
                estimated = true
                continue
            }
            defer { closedir(directory) }
            while let entry = readdir(directory) {
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
                }
                if name != ".", name != ".." { pending.append(path + "/" + name) }
            }
        }
    }
}

private func fileInfo(_ path: String) -> stat? {
    var info = stat()
    guard !path.utf8.contains(0), lstat(path, &info) == 0 else { return nil }
    return info
}

private func isComponent(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
}

func canonicalPath(_ path: String) -> String? {
    guard !path.utf8.contains(0), let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}

func containsPath(_ root: String, _ path: String) -> Bool {
    path.utf8.elementsEqual(root.utf8) || path.utf8.starts(with: (root == "/" ? "/" : root + "/").utf8)
}

private struct Distribution: Hashable {
    let name: String
    let version: String

    init(_ name: String, _ version: String) {
        self.name = PackageNameNormalizer.pep503(name)
        self.version = version
    }
}

private struct PipSite: Sendable {
    let path: String
    private var directories = [Distribution: [String]]()

    init?(_ location: String) {
        guard let path = canonicalPath(location),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        self.path = path
        for entry in entries where entry.lowercased().hasSuffix(".dist-info") {
            let directory = path + "/" + entry
            guard fileInfo(directory).map({ $0.st_mode & S_IFMT }) == S_IFDIR else { continue }
            let file = directory + "/METADATA"
            let key: Distribution
            if fileInfo(file).map({ $0.st_mode & S_IFMT }) == S_IFREG,
               let metadata = try? PipMetadata(file: URL(fileURLWithPath: file)), let version = metadata.version {
                key = Distribution(metadata.name, version)
            } else {
                let stem = entry.dropLast(".dist-info".count)
                guard let separator = stem.lastIndex(of: "-") else { continue }
                key = Distribution(String(stem[..<separator]), String(stem[stem.index(after: separator)...]))
            }
            directories[key, default: []].append(directory)
        }
    }

    func measure(_ package: Package, root: String?) -> Footprint? {
        var footprint = Footprint()
        let key = Distribution(package.name, package.version)
        let matches = directories[key] ?? []
        guard matches.count <= 1 else { return nil }
        if let directory = matches.first {
            let record = directory + "/RECORD"
            if let info = fileInfo(record) {
                guard info.st_mode & S_IFMT == S_IFREG,
                      let csv = try? String(contentsOfFile: record, encoding: .utf8),
                      let directoryInfo = fileInfo(directory) else { return nil }
                footprint.add(directoryInfo)
                let boundary = root.flatMap(canonicalPath).flatMap { containsPath($0, path) ? $0 : nil } ?? path
                for relative in recordPaths(csv) {
                    if let file = recordPath(relative, within: boundary), let info = fileInfo(file) {
                        footprint.add(info)
                    }
                }
                return footprint
            }
            footprint.walk(directory)
        }
        let names = [package.name, key.name, key.name.replacingOccurrences(of: "-", with: "_")]
        if let module = names.filter(isComponent).map({ path + "/" + $0 }).first(where: { fileInfo($0) != nil }) {
            footprint.walk(module)
        }
        footprint.estimated = true
        return footprint.files.isEmpty ? nil : footprint
    }

    private func recordPath(_ relative: String, within root: String) -> String? {
        guard !relative.hasPrefix("/"), !relative.utf8.contains(0) else { return nil }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard let last = parts.last, isComponent(String(last)) else { return nil }
        // Resolve intermediate links and ".." in filesystem order. lstat still sees the final link itself.
        let parent = path + "/" + parts.dropLast().joined(separator: "/")
        guard let resolved = canonicalPath(parent), containsPath(root, resolved) else { return nil }
        return resolved + "/" + last
    }
}

// A quoted path can itself contain commas, doubled quotes, and newlines.
private func recordPaths(_ csv: String) -> [String] {
    var paths = [String]()
    var field = ""
    var firstColumn = true
    var quoted = false
    var index = csv.startIndex
    while index < csv.endIndex {
        let character = csv[index]
        index = csv.index(after: index)
        switch character {
        case "\"":
            if quoted, index < csv.endIndex, csv[index] == "\"" {
                if firstColumn { field.append("\"") }
                index = csv.index(after: index)
            } else {
                quoted.toggle()
            }
        case "," where !quoted:
            firstColumn = false
        case "\r", "\n", "\r\n":
            if !quoted {
                if !field.isEmpty { paths.append(field) }
                field = ""
                firstColumn = true
            } else if firstColumn {
                field.append(character)
            }
        default:
            if firstColumn { field.append(character) }
        }
    }
    if !quoted, !field.isEmpty { paths.append(field) }
    return paths
}

private struct CargoInstalls: Decodable {
    struct Entry: Decodable {
        let bins: [String]
    }
    let installs: [String: Entry]

    var binsByPackage: [String: Set<String>] {
        var result = [String: Set<String>]()
        for (key, entry) in installs {
            let fields = key.split(separator: " ", maxSplits: 2)
            guard fields.count == 3 else { continue }
            result[fields.prefix(2).joined(separator: " "), default: []].formUnion(entry.bins.filter(isComponent))
        }
        return result
    }
}

private struct DiskUsageCalculator: Sendable {
    private var pipSites = [String: PipSite]()
    private var cargoBins = [String: [String: Set<String>]]()

    init(results: [PackageScanResult]) {
        let sites = results.filter { $0.providerID == "pip" }.flatMap(\.packages).compactMap(\.installPath)
        for site in Set(sites) { pipSites[site] = PipSite(site) }
        let cargoRoots = results.filter { $0.providerID == "cargo" }.flatMap(\.environments).compactMap(\.rootPath)
        for root in Set(cargoRoots) {
            let file = URL(fileURLWithPath: root).appendingPathComponent(".crates2.json")
            if let data = try? Data(contentsOf: file), let manifest = try? JSONDecoder().decode(CargoInstalls.self, from: data) {
                cargoBins[root] = manifest.binsByPackage
            }
        }
    }

    func measure(_ package: Package, root: String?) -> Footprint? {
        switch package.providerID {
        case "pip":
            return package.installPath.flatMap { pipSites[$0]?.measure(package, root: root) }
        case "cargo":
            guard let root, let bins = cargoBins[root]?["\(package.name) \(package.version)"] else { return nil }
            var footprint = Footprint()
            for bin in bins {
                if let info = fileInfo(root + "/bin/" + bin) { footprint.add(info) }
            }
            return footprint
        case "homebrew_formula", "homebrew_cask", "npm", "gem", "uv_tool":
            guard let path = package.installPath else { return nil }
            var footprint = Footprint()
            footprint.walk(path)
            return footprint.files.isEmpty ? nil : footprint
        default:
            return nil
        }
    }
}

public enum SizeSortMetric: String, Codable, CaseIterable, Sendable {
    case own, exclusive, closure

    fileprivate func bytes(of package: PackageSizeRecord) -> Int64? {
        switch self {
        case .own: package.ownBytes
        case .exclusive: package.exclusiveBytes
        case .closure: package.closureBytes
        }
    }
}

public struct SizeSummary: Encodable, Equatable, Sendable {
    public let totalBytes: Int64
    public let measuredPackages: Int
    public let unknownPackages: Int
}

public struct ProviderSizeRecord: Encodable, Equatable, Sendable {
    public let provider: String
    public let displayName: String
    public let packageCount: Int
    public let totalBytes: Int64
}

public struct PackageSizeRecord: Encodable, Equatable, Sendable {
    public let provider: String
    public let environment: String?
    public let environmentLabel: String?
    public let name: String
    public let version: String
    public let instanceId: String?
    public let installPath: String?
    public let ownBytes: Int64?
    public let exclusiveBytes: Int64?
    public let sharedBytes: Int64?
    public let closureBytes: Int64?
    public let estimated: Bool
    public let sizeUnavailable: Bool?

    fileprivate init(_ package: Package, footprints: [String: Footprint], graph: DependencyGraph) {
        provider = package.providerID
        environment = package.environmentId
        environmentLabel = package.environmentLabel
        name = package.name
        version = package.version
        instanceId = package.instanceId
        installPath = package.installPath
        let id = package.analysisKey
        guard let own = footprints[id] else {
            (ownBytes, exclusiveBytes, sharedBytes, closureBytes) = (nil, nil, nil, nil)
            estimated = false
            sizeUnavailable = true
            return
        }
        sizeUnavailable = nil
        estimated = own.estimated
        ownBytes = own.files.values.reduce(0, +)
        let closure = Set(graph.transitiveDependencies(of: id).map(\.id)).union([id])
        let exclusive = graph.exclusiveNodeIDs(for: id)
        var files = Files()
        for sharedID in closure.subtracting(exclusive) {
            if let footprint = footprints[sharedID] { files.merge(footprint.files) { first, _ in first } }
        }
        let shared = files.values.reduce(0, +)
        for exclusiveID in exclusive {
            if let footprint = footprints[exclusiveID] { files.merge(footprint.files) { first, _ in first } }
        }
        let total = files.values.reduce(0, +)
        sharedBytes = shared
        exclusiveBytes = total - shared
        closureBytes = total
    }

    fileprivate func precedes(_ other: Self, by metric: SizeSortMetric) -> Bool {
        let left = metric.bytes(of: self) ?? -1
        let right = metric.bytes(of: other) ?? -1
        if left != right { return left > right }
        let lhs = (provider, name.lowercased(), version, name, instanceId ?? "")
        let rhs = (other.provider, other.name.lowercased(), other.version, other.name, other.instanceId ?? "")
        if lhs != rhs { return lhs < rhs }
        return (environment ?? "", installPath ?? "") < (other.environment ?? "", other.installPath ?? "")
    }
}

public struct DiskUsageReport: Sendable {
    let clusterBytes: [String: Int64]
    public let summary: SizeSummary
    public let warnings: [String]
    public let byProvider: [ProviderSizeRecord]
    public let packages: [PackageSizeRecord]
}

public enum DiskUsageAnalyzer {
    public static func analyze(
        results: [PackageScanResult], graph: DependencyGraph, warnings: [String] = []
    ) async -> DiskUsageReport {
        let calculator = DiskUsageCalculator(results: results)
        let jobs = results.flatMap { result in
            let roots = Dictionary(uniqueKeysWithValues: result.environments.map { ($0.id, $0) })
            return result.packages.map { package in (package, package.environmentId.flatMap { roots[$0]?.rootPath }) }
        }
        let footprints = await withTaskGroup(of: (String, Footprint?).self) { group in
            var measured = [String: Footprint]()
            var jobs = jobs.makeIterator()
            func submitNext() {
                guard let (package, root) = jobs.next() else { return }
                group.addTask { (package.analysisKey, calculator.measure(package, root: root)) }
            }
            for _ in 0..<8 { submitNext() }
            for await (id, footprint) in group {
                measured[id] = footprint
                submitNext()
            }
            return measured
        }

        var clusterBytes = [String: Int64]()
        var global = Files()
        var records = [PackageSizeRecord]()
        var measured = 0
        let providers = results.map { result in
            var files = Files()
            for (environment, packages) in Dictionary(grouping: result.packages, by: \.environmentId) {
                var cluster = Files()
                for package in packages {
                    if let footprint = footprints[package.analysisKey] {
                        cluster.merge(footprint.files) { first, _ in first }
                        measured += 1
                    }
                    records.append(PackageSizeRecord(package, footprints: footprints, graph: graph))
                }
                clusterBytes[GraphCluster.id(result.providerID, environment)] = cluster.values.reduce(0, +)
                files.merge(cluster) { first, _ in first }
            }
            global.merge(files) { first, _ in first }
            return ProviderSizeRecord(provider: result.providerID, displayName: result.displayName,
                                      packageCount: result.packages.count, totalBytes: files.values.reduce(0, +))
        }
        return DiskUsageReport(
            clusterBytes: clusterBytes,
            summary: SizeSummary(totalBytes: global.values.reduce(0, +), measuredPackages: measured,
                                 unknownPackages: records.count - measured),
            warnings: warnings, byProvider: providers, packages: records.sorted { $0.precedes($1, by: .own) }
        )
    }
}

public struct SizeDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "size"
    public let generatedAt: String
    public let tool: ToolInfo
    public let query: String?
    public let sortBy: String?
    public let summary: SizeSummary
    public let warnings: [String]
    public let byProvider: [ProviderSizeRecord]
    public let packages: [PackageSizeRecord]

    public init(
        report: DiskUsageReport, query: String? = nil, sort: SizeSortMetric = .own, top: Int? = nil,
        generatedAt: String = SweepPkgJSON.timestamp(), tool: ToolInfo = ToolInfo()
    ) {
        self.query = query
        sortBy = sort.rawValue
        self.generatedAt = generatedAt
        self.tool = tool
        summary = report.summary
        warnings = report.warnings
        byProvider = report.byProvider
        var matches = report.packages
        if let query {
            let name = PackageNameQuery(query)
            matches = matches.filter { name.matches($0.name, provider: $0.provider) }
        }
        // The report already ranks packages by own bytes.
        if sort != .own { matches.sort { $0.precedes($1, by: sort) } }
        packages = top.map { Array(matches.prefix(max(0, $0))) } ?? matches
    }
}
