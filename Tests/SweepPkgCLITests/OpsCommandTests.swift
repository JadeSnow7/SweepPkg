import Foundation
import XCTest

final class OpsCommandTests: XCTestCase {
    private func fixture() throws -> CLIFixture {
        let fixture = try CLIFixture()
        let directory = fixture.directory
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return fixture
    }

    func testDuplicatesEvidenceAndSizeOptOut() throws {
        let cli = try fixture()
        let args = ["duplicates", "--provider", "homebrew_formula", "--current-env-only", "--json"]
        let document = try cli.run(args + ["--no-size"]).jsonObject()
        let group = try XCTUnwrap((document["groups"] as? [[String: Any]])?.first)
        let advice = try XCTUnwrap(group["recommendation"] as? [String: Any])
        XCTAssertEqual(advice["action"] as? String, "deduplicate")
        let instances = try XCTUnwrap(group["instances"] as? [[String: Any]])
        XCTAssertTrue(instances.allSatisfy { $0["inDegree"] != nil && $0["pathHit"] != nil && $0["ownBytes"] == nil })
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("state").path))
    }

    func testDryRunAndAuditedApplyViaFixtureCargo() throws {
        let cli = try fixture()
        let marker = cli.directory.appendingPathComponent("installed")
        try cli.script("cargo", """
            case "$*" in
              'install --list') if [ -f '\(marker.path)' ]; then echo 'demo v2:'; fi ;;
              'install demo --version 2') echo 2 > '\(marker.path)' ;;
              'uninstall demo') /bin/rm '\(marker.path)' ;;
              *) exit 91 ;;
            esac
            """)
        let args = ["ops", "install", "demo", "--provider", "cargo", "--version", "2"]
        let plan = try cli.run(args)
        XCTAssertEqual(plan.status, 0)
        XCTAssertTrue(plan.stdout.hasSuffix("Dry-run only — no changes were made. Re-run with --apply to execute this plan.\n"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("state").path))
        let receipt = try cli.run(args + ["--apply", "--json"]).jsonObject()
        let audit = try XCTUnwrap(receipt["audit"] as? [String: Any])
        XCTAssertEqual(receipt["status"] as? String, "succeeded")
        XCTAssertEqual((audit["diffSummary"] as? [String: Int])?["added"], 1)
        let path = try XCTUnwrap(audit["auditDir"] as? String)
        XCTAssertTrue(path.hasPrefix(cli.directory.appendingPathComponent("state/audit").path + "/"))
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: path)), ["before.json", "after.json", "receipt.json"])
        let removal = try cli.run(["ops", "uninstall", "demo", "--provider", "cargo", "--apply", "--no-audit-snapshot", "--json"]).jsonObject()
        XCTAssertEqual(removal["status"] as? String, "succeeded")
        XCTAssertNil(removal["audit"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testRegisteredVenvProtectsHomebrewRuntime() throws {
        let cli = try fixture()
        let prefix = cli.directory.appendingPathComponent("brew-root")
        let runtime = prefix.appendingPathComponent("Cellar/python@3.12/1/bin")
        let project = cli.directory.appendingPathComponent("registered/env")
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try "home = \(runtime.path)\n".write(to: project.appendingPathComponent("pyvenv.cfg"), atomically: false, encoding: .utf8)
        let python = project.appendingPathComponent("bin/python3")
        try "#!/bin/sh\necho '[]'\n".write(to: python, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path)
        try cli.script("brew", """
            case "$*" in
              'list --formula --versions') echo 'python@3.12 1' ;;
              '--prefix') echo '\(prefix.path)' ;;
              'info --json=v2 --installed') echo '{"formulae":[{"name":"python@3.12","dependencies":[],"installed":[{"version":"1","installed_on_request":false}]}]}' ;;
              *) exit 99 ;;
            esac
            """)
        let install = try cli.run(["ops", "install", "demo", "--provider", "pip", "--env", "registered/env",
                                   "--no-registry", "--json"]).jsonObject()
        let installStep = try XCTUnwrap((install["steps"] as? [[String: Any]])?.first)
        let selected = try XCTUnwrap(installStep["executable"] as? String)
        XCTAssertEqual(URL(fileURLWithPath: selected).resolvingSymlinksInPath(), python.resolvingSymlinksInPath())
        XCTAssertEqual(try cli.run(["env", "add", project.path]).status, 0)
        let args = ["ops", "autoremove", "--provider", "homebrew_formula", "--json"]
        let plan = try cli.run(args).jsonObject()
        let step = try XCTUnwrap((plan["steps"] as? [[String: Any]])?.first)
        XCTAssertEqual(step["safety"] as? String, "blocked")
        XCTAssertEqual((step["affectedEnvironments"] as? [String])?.count, 1)
        let blocked = try cli.run(args + ["--apply"])
        XCTAssertEqual(blocked.status, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("state").path))
        let ignored = try cli.run(args + ["--no-registry"]).jsonObject()
        XCTAssertEqual((ignored["steps"] as? [[String: Any]])?.first?["safety"] as? String, "safe")
    }

    func testBlockedTargetNeverExecutesAndInvalidArgumentsExitTwo() throws {
        let cli = try fixture()
        try cli.script("gem", """
            case "$*" in
              'list --local') echo 'demo (2, 1)' ;;
              'dependency --local') printf '%s\\n' 'Gem demo-1' 'Gem demo-2' ;;
              *) exit 0 ;;
            esac
            """)
        let args = ["ops", "uninstall", "demo", "--provider", "gem"]
        let dry = try cli.run(args)
        XCTAssertEqual(dry.status, 0)
        XCTAssertTrue(dry.stdout.contains("--force"))
        for flags in [[], ["--force"]] {
            let result = try cli.run(args + flags + ["--apply", "--json"])
            XCTAssertEqual(result.status, 1)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
            XCTAssertEqual(object["status"] as? String, "blocked")
            XCTAssertNil(object["audit"])
        }
        XCTAssertEqual(try cli.run(["ops", "install", "demo", "--provider", "cargo", "--version=-rf"]).status, 2)
        XCTAssertEqual(try cli.run(["ops", "install", "demo"]).status, 2)
        XCTAssertFalse(try String(contentsOf: cli.calls, encoding: .utf8).contains("gem uninstall"))
    }
}
