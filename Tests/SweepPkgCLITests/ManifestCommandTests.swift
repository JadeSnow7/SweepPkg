import Foundation
import XCTest

final class ManifestCommandTests: XCTestCase {
    func testExportRemovalDryRunApplyAndCheck() throws {
        let cli = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        let marker = cli.directory.appendingPathComponent("installed")
        try Data().write(to: marker)
        try cli.script("cargo", """
            case "$*" in
              'install --list') if [ -f '\(marker.path)' ]; then echo 'demo v2.0:'; fi ;;
              'install demo --version 2.0') : > '\(marker.path)' ;;
              *) exit 91 ;;
            esac
            """)
        let options = ["manifest.json", "--provider", "cargo", "--no-registry"]
        let check = ["manifest", "check"] + options + ["--json"]
        let sync = ["manifest", "sync"] + options + ["--pin-versions"]
        let exported = try cli.run(["manifest", "export"] + options + ["--json"]).jsonObject()
        XCTAssertEqual(exported["kind"] as? String, "manifest_exported")
        XCTAssertEqual(exported["packageCount"] as? Int, 1)
        try FileManager.default.removeItem(at: marker)
        let missing = try XCTUnwrap(cli.run(check).jsonObject()["summary"] as? [String: Int])
        XCTAssertEqual(missing["missing"], 1)
        let preview = try cli.run(sync)
        XCTAssertEqual(preview.status, 0)
        XCTAssertTrue(preview.stdout.hasSuffix("Dry-run only — no changes were made. Re-run with --apply to execute this plan.\n"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        let receipt = try cli.run(sync + ["--apply", "--json"]).jsonObject()
        XCTAssertEqual(receipt["status"] as? String, "succeeded")
        let audit = try XCTUnwrap(receipt["audit"] as? [String: Any])
        XCTAssertEqual((audit["diffSummary"] as? [String: Int])?["added"], 1)
        let summary = try XCTUnwrap(cli.run(check).jsonObject()["summary"] as? [String: Int])
        XCTAssertEqual(summary["missing"], 0)
        XCTAssertEqual(summary["satisfied"], 1)
        XCTAssertTrue(try cli.run(sync).stdout.contains("--apply"))
        let filtered = try cli.run(["manifest", "check", "manifest.json", "--provider", "gem", "--json"]).jsonObject()
        XCTAssertEqual((filtered["items"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual(try cli.run(["manifest", "export", "other.json", "--provider", "unknown"]).status, 2)
        try Data("{}".utf8).write(to: cli.directory.appendingPathComponent("manifest.json"))
        let invalid = try cli.run(check)
        XCTAssertEqual(invalid.status, 1)
        XCTAssertTrue(invalid.stderr.contains("manifest export"))
    }

    func testRegisteredPipTargetAcrossHomesAndMissingEnvironment() throws {
        let cli = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        let root = cli.directory.appendingPathComponent("project/.venv")
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("pyvenv.cfg"))
        let python = bin.appendingPathComponent("python3")
        try "#!/bin/sh\necho '[{\"name\":\"demo\",\"version\":\"1\"}]'\n".write(to: python, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path)
        XCTAssertEqual(try cli.run(["env", "add", root.path]).status, 0)
        let home = ["HOME": cli.directory.path]
        let options = ["portable.json", "--provider", "pip"]
        let exported = try cli.run(["manifest", "export"] + options + ["--json"], environment: home).jsonObject()
        XCTAssertEqual(exported["packageCount"] as? Int, 1)
        XCTAssertEqual(try cli.run(["manifest", "export", "empty.json", "--provider", "pip", "--no-registry", "--json"],
                                   environment: home).jsonObject()["packageCount"] as? Int, 0)
        let newHome = ["HOME": cli.directory.appendingPathComponent("other-home").path]
        let check = try cli.run(["manifest", "check"] + options + ["--json"], environment: newHome).jsonObject()
        XCTAssertEqual((check["summary"] as? [String: Int])?["missingEnvironments"], 1)
        let row = try XCTUnwrap((check["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["environmentPath"] as? String, "~/project/.venv")
        XCTAssertEqual(row["status"] as? String, "missing_environment")
        let args = ["manifest", "sync"] + options
        XCTAssertTrue(try cli.run(args, environment: newHome).stdout.contains("--force"))
        let result = try cli.run(args + ["--force", "--apply", "--json"], environment: newHome)
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.stdout.contains("\"blocked\""))
        XCTAssertFalse(try String(contentsOf: cli.calls, encoding: .utf8).contains("pip install"))
    }
}
