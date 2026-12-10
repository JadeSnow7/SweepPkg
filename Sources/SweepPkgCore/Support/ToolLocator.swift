import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct ToolLocator: Sendable {
    public static let searchPaths: [String] = {
        let home = NSHomeDirectory()
        return [
            "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
            "\(home)/.cargo/bin", "\(home)/go/bin", "\(home)/.composer/vendor/bin",
            "/opt/local/bin", "/usr/pkg/bin", "\(home)/.local/bin",
            "\(home)/Library/Python/3.9/bin", "\(home)/Library/Python/3.10/bin",
            "\(home)/Library/Python/3.11/bin", "\(home)/Library/Python/3.12/bin",
        ]
    }()

    private static func directories(in environment: [String: String], includingSbin: Bool, searchPaths: [String] = searchPaths) -> [String] {
        var directories = environment["PATH"]?.components(separatedBy: ":") ?? []
        directories += searchPaths
        if includingSbin {
            directories += ["/opt/homebrew/sbin", "/usr/local/sbin", "/usr/sbin", "/sbin"]
        }
        var seen = Set<String>()
        return directories.filter { seen.insert($0).inserted }
    }

    public static func find(_ name: String) -> URL? {
        find(name, environment: ProcessInfo.processInfo.environment)
    }

    public static func find(
        _ name: String, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        find(name, environment: environment, searchPaths: searchPaths)
    }

    static func find(_ name: String, environment: [String: String], searchPaths: [String]) -> URL? {
        var fallbackPaths = searchPaths
        if name == "cargo", let cargoHome = environment["CARGO_HOME"], !cargoHome.isEmpty {
            fallbackPaths.insert("\(cargoHome)/bin", at: 0)
        }
        for directory in directories(in: environment, includingSbin: false, searchPaths: fallbackPaths) {
            // An empty PATH component designates the current working directory.
            let base = URL(fileURLWithPath: directory.isEmpty ? "." : directory, isDirectory: true)
            let url = base.appendingPathComponent(name, isDirectory: false)
            if isExecutableFile(url.path) { return url }
        }
        return nil
    }

    static func isExecutableFile(_ path: String) -> Bool {
        // stat follows a symlink for the type check while preserving the executable path we return.
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
            && FileManager.default.isExecutableFile(atPath: path)
    }

    public static var packageFinderEnvironment: [String: String] {
        packageFinderEnvironment(from: ProcessInfo.processInfo.environment)
    }

    public static func packageFinderEnvironment(
        from environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var result = environment
        result["PATH"] = directories(in: environment, includingSbin: true).joined(separator: ":")
        result["LANG"] = "en_US.UTF-8"
        result["LC_ALL"] = "en_US.UTF-8"
        result["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        result["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        result["NO_UPDATE_NOTIFIER"] = "1"
        result["PIP_DISABLE_PIP_VERSION_CHECK"] = "1"
        result["CARGO_TERM_COLOR"] = "never"
        return result
    }
}
