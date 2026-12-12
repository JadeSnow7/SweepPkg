import Foundation
import XCTest

struct CLIResult {
    let status: Int32
    let stdout: String
    let stderr: String

    func jsonObject(file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        XCTAssertEqual(status, 0, stderr, file: file, line: line)
        XCTAssertEqual(stderr, "", file: file, line: line)
        XCTAssertTrue(stdout.hasSuffix("\n"), file: file, line: line)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any], file: file, line: line)
    }
}

final class CLIFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var calls: URL { directory.appendingPathComponent("calls") }

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try script("brew", """
            case "$*" in
              'list --formula --versions') printf '%s\\n' 'zeta 1' 'OpenSSL 2 10' ;;
              'list --cask --versions') exit 0 ;;
              '--prefix') echo /brew ;;
              *) exit 99 ;;
            esac
            """)
        try installNpmPackages(["typescript": [:]])
        try script("python3", "printf '%s\\n' 'fixture error' 'second line' >&2; exit 23")
        try script("gem", "exit 0")
        try script("cargo", "exit 0")
        try script("uv", "exit 0")
    }

    func installNpmPackages(_ packages: [String: [String: String]]) throws {
        let root = directory.appendingPathComponent("node_modules")
        for (name, dependencies) in packages {
            let path = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["dependencies": dependencies])
                .write(to: path.appendingPathComponent("package.json"))
        }
        let installed = packages.mapValues { _ in ["version": "5"] }
        let listing = try JSONSerialization.data(withJSONObject: ["dependencies": installed])
        try listing.write(to: directory.appendingPathComponent("npm-list.json"))
        try script("npm", """
            case "$*" in
              'ls -g --depth=0 --json') /bin/cat '\(directory.path)/npm-list.json' ;;
              'root -g') echo '\(root.path)' ;;
              *) exit 99 ;;
            esac
            """)
    }

    func script(_ name: String, _ body: String) throws {
        let url = directory.appendingPathComponent(name)
        let source = "#!/bin/sh\necho '\(name)' \"$@\" >> \"$SWEEP_TEST_CALLS\"\n" + body + "\n"
        try source.write(to: url, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func run(_ arguments: [String], environment: [String: String] = [:]) throws -> CLIResult {
        #if os(macOS)
        let testBundle = Bundle(for: SweepPkgCLITests.self).bundleURL
        #else
        let testBundle = URL(fileURLWithPath: CommandLine.arguments[0])
        #endif
        let process = Process()
        process.executableURL = testBundle.deletingLastPathComponent().appendingPathComponent("sweep-pkg")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ["PATH": directory.path, "SWEEP_TEST_CALLS": calls.path,
                               "SWEEP_PKG_STATE_DIR": directory.appendingPathComponent("state").path,
                               "SWEEP_PKG_REGISTRY_PATH": directory.appendingPathComponent("registry.json").path].merging(environment) { _, value in value }

        // Drain stdout while the child runs. A separate stderr file cannot fill a second pipe.
        let stdout = Pipe()
        let stderr = directory.appendingPathComponent("stderr")
        try Data().write(to: stderr)
        let errors = try FileHandle(forWritingTo: stderr)
        process.standardOutput = stdout
        process.standardError = errors
        try process.run()
        let output = try stdout.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        try errors.close()
        return CLIResult(
            status: process.terminationStatus,
            stdout: try XCTUnwrap(String(data: output, encoding: .utf8)),
            stderr: try String(contentsOf: stderr, encoding: .utf8)
        )
    }
}
