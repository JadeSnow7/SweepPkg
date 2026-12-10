import Foundation
@testable import SweepPkgCore
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct ToolLocatorTests {
    @Test func searchesPathInOrderAndPreservesSymlinks() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = root.appendingPathComponent("first")
        let second = root.appendingPathComponent("second")
        try files.createDirectory(at: first, withIntermediateDirectories: true)
        defer { try! files.removeItem(at: root) }
        try files.createDirectory(at: second, withIntermediateDirectories: true)
        let firstTool = first.appendingPathComponent("sh")
        let secondTool = second.appendingPathComponent("sh")
        for link in [firstTool, secondTool] {
            try files.createSymbolicLink(atPath: link.path, withDestinationPath: "/bin/sh")
        }
        let environment = ["PATH": "\(first.path):\(second.path)"]
        #expect(ToolLocator.find("sh", environment: environment)?.path == firstTool.path)

        try files.removeItem(at: firstTool)
        try files.createDirectory(at: firstTool, withIntermediateDirectories: false)
        #expect(ToolLocator.find("sh", environment: environment)?.path == secondTool.path)
        try files.removeItem(at: firstTool)
        try #require(mkfifo(firstTool.path, 0o755) == 0)
        #expect(ToolLocator.find("sh", environment: environment)?.path == secondTool.path)
        try files.removeItem(at: secondTool)
        try Data().write(to: secondTool)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: secondTool.path)
        let fallback = try #require(ToolLocator.find("sh", environment: environment))
        #expect(ToolLocator.searchPaths.contains(fallback.deletingLastPathComponent().path))
    }

    @Test func cargoHomeIsSearchedBetweenPathAndFixedDirectories() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let path = root.appendingPathComponent("path")
        let cargoBin = root.appendingPathComponent("bin")
        let fixed = root.appendingPathComponent("fixed")
        defer { try? files.removeItem(at: root) }
        for directory in [path, cargoBin, fixed] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            try files.createSymbolicLink(atPath: directory.appendingPathComponent("cargo").path, withDestinationPath: "/bin/sh")
        }
        let env = ["PATH": path.path, "CARGO_HOME": root.path]
        for directory in [path, cargoBin, fixed] {
            let expected = directory.appendingPathComponent("cargo")
            #expect(ToolLocator.find("cargo", environment: env, searchPaths: [fixed.path])?.path == expected.path)
            try files.removeItem(at: expected)
        }
    }

    @Test func inheritsEnvironmentAndAppliesScanOverrides() {
        var input = [
            "PATH": "/example:/usr/bin:/example:/usr/sbin", "HOME": "/home/example",
            "VIRTUAL_ENV": "/venv", "PYENV_VERSION": "3.12", "CUSTOM": "value",
            "USER": "test", "SHELL": "/bin/sh",
        ]
        let overrides = [
            "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8", "CARGO_TERM_COLOR": "never", "HOMEBREW_NO_AUTO_UPDATE": "1",
            "HOMEBREW_NO_INSTALL_CLEANUP": "1", "NO_UPDATE_NOTIFIER": "1", "PIP_DISABLE_PIP_VERSION_CHECK": "1",
        ]
        for key in overrides.keys { input[key] = "old" }
        let result = ToolLocator.packageFinderEnvironment(from: input)
        for (key, value) in input where overrides[key] == nil && key != "PATH" {
            #expect(result[key] == value)
        }
        for (key, value) in overrides { #expect(result[key] == value) }
        let expectedPath = ["/example", "/usr/bin", "/usr/sbin"]
            + ToolLocator.searchPaths.filter { $0 != "/usr/bin" }
            + ["/opt/homebrew/sbin", "/usr/local/sbin", "/sbin"]
        #expect(result["PATH"] == expectedPath.joined(separator: ":"))
        for key in ["HOMEBREW_PREFIX", "HOMEBREW_CELLAR", "HOMEBREW_REPOSITORY"] {
            #expect(result[key] == nil)
            input[key] = "/custom"
            #expect(ToolLocator.packageFinderEnvironment(from: input)[key] == "/custom")
        }
    }
}
