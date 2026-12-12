import Foundation
import XCTest

final class LinkCommandTests: XCTestCase {
    private func fixture() throws -> CLIFixture {
        let cli = try CLIFixture()
        let dir = cli.directory
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return cli
    }

    func testCheckAndRepairJSON() throws {
        let cli = try fixture()
        let home = ["HOME": cli.directory.path]
        let link = cli.directory.appendingPathComponent("dangling").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "missing")
        let options = ["--scope", cli.directory.path, "--no-registry", "--json"]
        let check = try cli.run(["link", "check"] + options, environment: home).jsonObject()
        XCTAssertEqual(check["schemaVersion"] as? Int, 2)
        XCTAssertEqual(check["kind"] as? String, "link_check")
        let issues = try XCTUnwrap(check["brokenSymlinks"] as? [[String: String]])
        XCTAssertEqual(issues.first { $0["path"] == link }?["rawTarget"], "missing")
        let plan = try cli.run(["link", "repair"] + options, environment: home).jsonObject()
        XCTAssertEqual(plan["kind"] as? String, "operation_plan")
        XCTAssertEqual(plan["dryRun"] as? Bool, true)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link), "missing")
    }

    func testInvalidRepairScopeStopsBeforeScanningOrApplying() throws {
        let cli = try fixture()
        let result = try cli.run(["link", "repair", "--scope", "absent", "--apply"])
        XCTAssertEqual(result.status, 2)
        XCTAssertTrue(result.stderr.contains("--scope"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testRelinkPlanReceiptAndReminders() throws {
        let cli = try fixture()
        let link = cli.directory.appendingPathComponent("link").path
        let destination = cli.directory.appendingPathComponent("destination").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/old")
        let args = ["link", "relink", "--scope", cli.directory.path, "--from", "/old", "--to", destination]
        let blocked = try cli.run(args)
        XCTAssertEqual(blocked.status, 0)
        XCTAssertTrue(blocked.stdout.hasSuffix("Dry-run only — no changes were made. Re-run with --apply to execute safe/caution steps, or add --force to override blocked steps.\n"))
        let refusal = try cli.run(args + ["--apply", "--json"])
        XCTAssertEqual(refusal.status, 1)
        XCTAssertEqual(refusal.stderr, "")
        let blockedReceipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(refusal.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(blockedReceipt["status"] as? String, "blocked")
        XCTAssertTrue(refusal.stdout.contains("New symlink target does not exist"))
        XCTAssertTrue(refusal.stdout.contains("--force"))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link), "/old")

        try Data().write(to: URL(fileURLWithPath: destination))
        let preview = try cli.run(args + ["--no-color"])
        XCTAssertEqual(preview.status, 0)
        XCTAssertTrue(preview.stdout.hasSuffix("Dry-run only — no changes were made. Re-run with --apply to execute this plan.\n"))
        let plan = try cli.run(args + ["--json"]).jsonObject()
        XCTAssertEqual(plan["command"] as? String, "link relink")
        XCTAssertEqual(plan["summary"] as? [String: Int], ["totalSteps": 1, "safeSteps": 1, "cautionSteps": 0, "blockedSteps": 0, "estimatedReclaimBytes": 0])
        let receipt = try cli.run(args + ["--json", "--apply"]).jsonObject()
        XCTAssertEqual(receipt["kind"] as? String, "operation_receipt")
        XCTAssertEqual(receipt["status"] as? String, "succeeded")
        XCTAssertEqual(receipt["dryRun"] as? Bool, false)
        let results = try XCTUnwrap(receipt["results"] as? [[String: Any]])
        let steps = try XCTUnwrap(receipt["steps"] as? [[String: Any]])
        XCTAssertEqual(results.first?["stepId"] as? String, steps.first?["stepId"] as? String)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link), destination)
        XCTAssertTrue(try cli.run(args).stdout.hasSuffix("Nothing needs changing.\n"))
    }

    func testRelinkScopeDefaultsIsolationAndValidation() throws {
        let cli = try fixture()
        let home = ["HOME": cli.directory.path]
        let args = ["link", "relink", "--from", "/old", "--to", "/new"]
        let empty = try cli.run(args, environment: home)
        XCTAssertEqual(empty.status, 2)
        XCTAssertTrue(empty.stderr.contains("--scope"))
        for (from, to) in [("", "/new"), ("/old", ""), ("/old", "/old/")] {
            XCTAssertEqual(try cli.run(["link", "relink", "--scope", ".", "--from", from, "--to", to]).status, 2)
        }
        let dir = cli.directory.appendingPathComponent("node")
        let bin = dir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: cli.directory.appendingPathComponent("npm"), to: bin.appendingPathComponent("npm"))
        try FileManager.default.createSymbolicLink(atPath: bin.appendingPathComponent("link").path, withDestinationPath: "/old")
        XCTAssertEqual(try cli.run(["env", "add", dir.path], environment: home).status, 0)
        let defaults = try cli.run(args + ["--json"], environment: home).jsonObject()
        XCTAssertEqual((defaults["steps"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(try cli.run(args + ["--no-registry"], environment: home).status, 2)
        try FileManager.default.createDirectory(at: cli.directory.appendingPathComponent(".local/bin"), withIntermediateDirectories: true)
        let localOnly = try cli.run(args + ["--no-registry", "--json"], environment: home).jsonObject()
        XCTAssertEqual((localOnly["steps"] as? [[String: Any]])?.count, 0)
    }
}
