import Foundation
import XCTest

final class EnvironmentCommandTests: XCTestCase {
    private func fixture() throws -> CLIFixture {
        let cli = try CLIFixture()
        let directory = cli.directory
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return cli
    }

    func testEnvLifecycle() throws {
        let cli = try fixture()
        let project = cli.directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let added = try cli.run(["env", "add", "./project", "--json"]).jsonObject()
        XCTAssertEqual(added["schemaVersion"] as? Int, 2)
        XCTAssertEqual(added["kind"] as? String, "env_mutation")
        XCTAssertEqual(added["status"] as? String, "added")
        XCTAssertEqual(added["dryRun"] as? Bool, false)
        let listed = try cli.run(["env", "list", "--kind", "workspace", "--check", "--json"]).jsonObject()
        XCTAssertEqual(listed["kind"] as? String, "env_list")
        let entry = try XCTUnwrap((listed["entries"] as? [[String: Any]])?.first)
        XCTAssertEqual(entry["valid"] as? Bool, true)
        let id = try XCTUnwrap(entry["id"] as? String)
        XCTAssertEqual(try cli.run(["env", "remove", id, "--json"]).jsonObject()["totalEntries"] as? Int, 0)
        XCTAssertEqual(try cli.run(["env", "remove", id]).status, 1)
        XCTAssertEqual(try cli.run(["env", "add", "project", "--kind", "node"]).status, 2)
        XCTAssertEqual(try cli.run(["env", "add", "project", "--label", "my-project"]).status, 0)
        try FileManager.default.removeItem(at: project)
        XCTAssertEqual(try cli.run(["env", "prune", "--json"]).jsonObject()["dryRun"] as? Bool, true)
        XCTAssertTrue(try cli.run(["env", "prune", "--no-color"]).stdout.hasSuffix(
            "Dry-run only — no changes were made. Re-run with --apply to execute this plan.\n"))
        let applied = try cli.run(["env", "prune", "--apply", "--json"]).jsonObject()
        XCTAssertEqual(applied["status"] as? String, "pruned")
        let affected = try XCTUnwrap(applied["affectedEntries"] as? [[String: Any]])
        XCTAssertEqual(affected.count, 1)
        XCTAssertEqual(affected.first?["valid"] as? Bool, false)
        XCTAssertEqual(affected.first?["reason"] as? String, "Path does not exist")
        XCTAssertEqual(applied["totalEntries"] as? Int, 0)
    }

    func testWorkspaceRootsAndInvalidRegistryFallback() throws {
        let cli = try fixture()
        let project = cli.directory.appendingPathComponent("workspace")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        XCTAssertEqual(try cli.run(["env", "add", project.path]).status, 0)
        for args in [["worktrees", "--no-ai-roots"], ["artifacts"], ["reclaim", "--no-packages", "--no-ai-roots"]] {
            func roots(_ flags: [String]) throws -> [String] {
                let json = try cli.run(args + ["--json"] + flags, environment: ["HOME": cli.directory.path]).jsonObject()
                return try XCTUnwrap(json["scannedRoots"] as? [String]).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
            }
            XCTAssertEqual(try roots([]), [project.resolvingSymlinksInPath().path])
            XCTAssertEqual(try roots(["--root", "."]), [cli.directory.resolvingSymlinksInPath().path])
            XCTAssertEqual(try roots(["--no-registry"]), [cli.directory.resolvingSymlinksInPath().path])
        }
        try Data("{".utf8).write(to: cli.directory.appendingPathComponent("registry.json"))
        let result = try cli.run(["env", "list"])
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.stderr.contains("registry.json"))
        let args = ["list", "--provider", "cargo", "--json"]
        let fallback = try cli.run(args)
        XCTAssertEqual(fallback.status, 0)
        XCTAssertTrue(fallback.stderr.contains("Warning:"))
        XCTAssertEqual(try cli.run(args + ["--no-registry"]).stderr, "")
    }

    func testReclaimScansRegisteredEnvironmentEvenWithExplicitRoot() throws {
        let cli = try fixture()
        let bin = cli.directory.appendingPathComponent("registered/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let python = bin.appendingPathComponent("python3")
        let marker = cli.directory.appendingPathComponent("registered-scan")
        try """
            #!/bin/sh
            echo called > "$SWEEP_TEST_MARKER"
            echo '[]'
            """.write(to: python, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path)
        XCTAssertEqual(try cli.run(["env", "add", "registered"]).status, 0)
        let args = ["reclaim", "--root", ".", "--no-ai-roots", "--json"]
        let env = ["HOME": cli.directory.path, "SWEEP_TEST_MARKER": marker.path]
        for isolation in ["--no-packages", "--no-registry"] {
            XCTAssertEqual(try cli.run(args + [isolation], environment: env).status, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        }
        XCTAssertEqual(try cli.run(args, environment: env).status, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    func testPipCacheSuggestion() throws {
        let cli = try fixture()
        let json = try cli.run(["caches", "--category", "package_cache", "--include-missing", "--json"],
                               environment: ["HOME": cli.directory.path]).jsonObject()
        let entries = try XCTUnwrap(json["entries"] as? [[String: Any]])
        XCTAssertEqual(entries.first { $0["ecosystem"] as? String == "pip" }?["suggestedCommand"] as? String, "python3 -m pip cache purge")
    }
}
