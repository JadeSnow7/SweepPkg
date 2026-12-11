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

struct DiskFootprint: Sendable {
    var files = [FileIdentity: Int64]()
    var estimated = false

    static func bytes(at path: String, excludingNames: Set<String> = []) -> Int64 {
        var footprint = Self()
        footprint.walk(path, excludingNames: excludingNames)
        return footprint.files.values.reduce(0, +)
    }

    mutating func add(_ info: stat) {
        let id = FileIdentity(dev: UInt64(truncatingIfNeeded: info.st_dev), ino: UInt64(truncatingIfNeeded: info.st_ino))
        files[id] = Int64(info.st_blocks) * 512
    }

    mutating func walk(_ root: String, excludingNames: Set<String> = []) {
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
                let name = entryName(entry)
                if name != ".", name != "..", !excludingNames.contains(name) { pending.append(path + "/" + name) }
            }
        }
    }
}

// Foundation omits AppleDouble (._*) entries on macOS. Git audits and physical byte counts need them.
func directoryNames(at path: String) throws -> [String] {
    guard let directory = opendir(path) else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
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

func containsPath(_ root: String, _ path: String) -> Bool {
    path.utf8.elementsEqual(root.utf8) || path.utf8.starts(with: (root == "/" ? "/" : root + "/").utf8)
}
