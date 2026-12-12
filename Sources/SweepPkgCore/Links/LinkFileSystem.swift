import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct LinkError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

enum LinkFileSystem {
    static func failure(_ operation: String, _ path: String, code: Int32 = errno) -> LinkError {
        LinkError("\(operation) \(path): \(String(cString: strerror(code)))")
    }

    static func rawTarget(_ path: String, in directory: Int32 = AT_FDCWD) throws -> String {
        var bytes = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = bytes.withUnsafeMutableBufferPointer { buffer in
            readlinkat(directory, path, buffer.baseAddress!, buffer.count)
        }
        guard length >= 0 else { throw failure("readlink", path) }
        guard length < bytes.count, let target = String(bytes: bytes.prefix(length).map(UInt8.init(bitPattern:)), encoding: .utf8) else {
            throw LinkError("Cannot represent symlink target at \(path) as UTF-8.")
        }
        return target
    }

    static func isBroken(_ path: String, in directory: Int32 = AT_FDCWD) -> Bool {
        var info = stat()
        return fstatat(directory, path, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_mode & S_IFMT == S_IFLNK
            && fstatat(directory, path, &info, 0) != 0
    }

    static func protectsShellConfig(_ path: String) -> Bool {
        [".zshrc", ".bashrc", "config.fish"].contains(URL(fileURLWithPath: path).lastPathComponent.lowercased())
    }
}
