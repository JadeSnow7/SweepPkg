import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

struct FileIdentity: Hashable, Sendable {
    let dev: UInt64
    let ino: UInt64

    init(_ info: stat) {
        dev = UInt64(truncatingIfNeeded: info.st_dev)
        ino = UInt64(truncatingIfNeeded: info.st_ino)
    }
}

struct DiskFootprint: Sendable {
    var files = [FileIdentity: Int64]()
    var estimated = false
    var fileCount = 0
    var lastModified: Date?
    var physicalBytes: Int64 { files.values.reduce(0, +) }

    static func bytes(at path: String, excludingNames: Set<String> = []) -> Int64 {
        var footprint = Self()
        footprint.walk(path, excludingNames: excludingNames)
        return footprint.physicalBytes
    }

    mutating func add(_ info: stat) {
        let date = modificationDate(info)
        lastModified = max(lastModified ?? date, date)
        if files.updateValue(Int64(info.st_blocks) * 512, forKey: FileIdentity(info)) == nil,
           info.st_mode & S_IFMT != S_IFDIR { fileCount += 1 }
    }

    mutating func walk(_ root: String, excludingNames: Set<String> = []) {
        // POSIX follows a final symlink when its path has a trailing slash, even in lstat.
        var start = root[...]
        while start.count > 1 && start.last == "/" { start.removeLast() }
        var pending = [String(start)]
        while let path = pending.popLast() {
            guard let info = fileInfo(path) else { estimated = true; continue }
            add(info)
            guard info.st_mode & S_IFMT == S_IFDIR else { continue }
            do {
                for name in try directoryNames(at: path) where !excludingNames.contains(name) {
                    pending.append(path + "/" + name)
                }
            } catch {
                estimated = true
            }
        }
    }
}

// Foundation omits AppleDouble (._*) entries on macOS. Git audits and physical byte counts need them.
func directoryNames(at path: String) throws -> [String] {
    try readDirectoryNames(owning: open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC))
}

func directoryNames(descriptor: Int32) throws -> [String] {
    // fdopendir owns its descriptor; keep the caller's descriptor for openat traversal.
    return try readDirectoryNames(owning: dup(descriptor))
}

private func readDirectoryNames(owning fd: Int32) throws -> [String] {
    guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    guard let directory = fdopendir(fd) else {
        let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        close(fd)
        throw error
    }
    defer { closedir(directory) }
    var names = [String]()
    while true {
        errno = 0
        guard let entry = readdir(directory) else {
            if errno != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            return names
        }
        let name = entryName(entry)
        if name != ".", name != ".." { names.append(name) }
    }
}

private func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
    withUnsafePointer(to: &entry.pointee.d_name) {
        String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
    }
}

func fileInfo(_ path: String) -> stat? {
    var info = stat()
    guard !path.utf8.contains(0), lstat(path, &info) == 0 else { return nil }
    return info
}

func canonicalPath(_ path: String) -> String? {
    guard !path.utf8.contains(0), let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}

// Resolve parent aliases such as /var on macOS while preserving the final entry for lstat.
func entryPath(_ path: String) -> String {
    var entry = path[...]
    while entry.count > 1 {
        if entry.last == "/" { entry.removeLast() }
        else if entry.hasSuffix("/.") { entry.removeLast() }
        else { break }
    }
    let url = URL(fileURLWithPath: String(entry))
    if fileInfo(url.path).map({ $0.st_mode & S_IFMT }) != S_IFLNK {
        return canonicalPath(url.path) ?? url.path
    }
    let parent = url.deletingLastPathComponent().path
    guard let resolved = canonicalPath(parent) else { return url.path }
    return (resolved as NSString).appendingPathComponent(url.lastPathComponent)
}

func containsPath(_ root: String, _ path: String) -> Bool {
    path.utf8.elementsEqual(root.utf8) || path.utf8.starts(with: (root == "/" ? "/" : root + "/").utf8)
}

func modificationDate(_ info: stat) -> Date {
    #if os(Linux)
    let time = info.st_mtim
    #else
    let time = info.st_mtimespec
    #endif
    return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
}

func shellQuote(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
