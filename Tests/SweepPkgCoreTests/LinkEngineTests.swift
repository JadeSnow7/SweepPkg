import Foundation
@testable import SweepPkgCore
import XCTest

private actor BrewRunner: CommandRunning {
    let info: String
    let failOn: String?
    var mutations: [[String]] = []
    var executables: [String] = []

    init(info: String = #"{"formulae":[]}"#, failOn: String? = nil) { self.info = info; self.failOn = failOn }

    func run(executable: String, arguments: [String], environment: [String: String]) async -> CommandResult {
        executables.append(executable)
        let query = arguments == ["info", "--json=v2", "--installed"]
        if !query { mutations.append(arguments) }
        let failed = arguments.first == failOn
        return CommandResult(exitCode: failed ? 23 : 0, terminationStatus: failed ? 23 : 0,
                             stdout: Data((query ? info : "").utf8), stderr: Data((failed ? "fixture failure" : "").utf8),
                             stdoutTruncated: false, stderrTruncated: false, outputMayBeIncomplete: false, reason: .exit)
    }
}

final class LinkEngineTests: XCTestCase, @unchecked Sendable {
    private let fm = FileManager.default
    private let info = """
    {"formulae":[
      {"name":"node","installed":[{}],"keg_only":false,"linked_keg":"24"},
      {"name":"node@22","installed":[{}],"keg_only":true,"linked_keg":null,"conflicts_with":["other"]},
      {"name":"other","installed":[{}],"keg_only":false,"linked_keg":"1"},
      {"name":"node@20","installed":[{}],"keg_only":false,"linked_keg":null},
      {"name":"absent","installed":[],"keg_only":false,"linked_keg":null}
    ]}
    """

    private func temporary() throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func analyzer(_ root: URL, path: [String] = [], runner: BrewRunner? = nil, scans: [PackageScanResult] = []) -> LinkAnalyzer {
        LinkAnalyzer(environment: ["PATH": path.joined(separator: ":")], homeDir: root.path,
                     runner: runner ?? BrewRunner(), toolFinder: { _ in runner == nil ? nil : root.appendingPathComponent("brew/bin/brew") },
                     scanResults: scans)
    }

    func testShadowingUsesPATHOrderAndPhysicalIdentity() async throws {
        let root = try temporary()
        let dirs = [".cargo/bin", "alias", "hardlink", ".venv/bin", ".local/share/uv/tools/demo/bin",
                    "lib/node_modules/demo/bin", ".gem/bin", "brew/bin", "custom"].map { root.appendingPathComponent($0) }
        for dir in dirs { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        func binary(_ dir: URL, _ name: String) throws {
            let url = dir.appendingPathComponent(name)
            try Data().write(to: url)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        for name in ["one", "different"] {
            try binary(dirs[0], name)
            let original = dirs[0].appendingPathComponent(name).path
            try fm.createSymbolicLink(atPath: dirs[1].appendingPathComponent(name).path, withDestinationPath: original)
            XCTAssertEqual(link(original, dirs[2].appendingPathComponent(name).path), 0)
        }
        for dir in dirs.dropFirst(3) { try binary(dir, "different") }
        try fm.createDirectory(at: dirs[3].appendingPathComponent("one"), withIntermediateDirectories: false)
        try Data().write(to: dirs[4].appendingPathComponent("one"))
        let report = await analyzer(root, path: dirs.map(\.path) + [dirs[0].path], runner: BrewRunner()).check()
        XCTAssertEqual(report.shadowing.map(\.command), ["different"])
        let issue = try XCTUnwrap(report.shadowing.first)
        XCTAssertEqual(issue.active.ecosystem, "cargo")
        XCTAssertEqual(issue.active.path, dirs[0].appendingPathComponent("different").path)
        XCTAssertEqual(issue.shadowed.map(\.ecosystem), ["pip", "uv_tool", "npm", "gem", "homebrew", "custom"])
    }

    func testBrewDiagnosisRepairAndFailures() async throws {
        let root = try temporary()
        let runner = BrewRunner(info: info)
        let engine = analyzer(root, runner: runner)
        let check = await engine.check()
        XCTAssertEqual(check.unlinkedFormulae.map(\.name), ["node@20"])
        let plan = try await LinkPlanner(analyzer: engine).repair()
        XCTAssertEqual(plan.steps.map(\.safety), [.safe])
        let receipt = await LinkExecutor(runner: runner).apply(plan)
        XCTAssertEqual(receipt.status, .succeeded)
        let mutations = await runner.mutations
        XCTAssertEqual(mutations, [["link", "node@20"]])
        let failed = await analyzer(root, runner: BrewRunner(failOn: "info")).check()
        XCTAssertTrue(failed.warnings.joined().contains("fixture failure"))
        XCTAssertTrue(failed.unlinkedFormulae.isEmpty)
        let absent = await analyzer(root).check()
        XCTAssertTrue(absent.unlinkedFormulae.isEmpty)
        XCTAssertTrue(absent.warnings.isEmpty)
    }

    func testRepairCombinesSourcesAndRechecksTypeAndDestination() async throws {
        let root = try temporary()
        let bin = root.appendingPathComponent(".local/bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let paths = ["broken", "became-file", "became-dir", "recovered", ".bashrc"].map { bin.appendingPathComponent($0).path }
        for path in paths { try fm.createSymbolicLink(atPath: path, withDestinationPath: path + ".missing") }
        let packagePath = root.appendingPathComponent("package").path
        try fm.createSymbolicLink(atPath: packagePath, withDestinationPath: "relative")
        let scans = [PackageScanResult(providerID: "pip", displayName: "pip", status: .ok, packages:
            [Package(name: "sample", version: "1", providerID: "pip", installPath: packagePath)])]
        let engine = analyzer(root, scans: scans)
        let check = await engine.check(scopes: [bin.path])
        XCTAssertEqual(check.brokenSymlinks.count, 6)
        XCTAssertEqual(check.brokenSymlinks.first { $0.path == packagePath }?.rawTarget, "relative")
        let plan = try await LinkPlanner(analyzer: engine).repair(scopes: [bin.path])
        XCTAssertEqual(plan.summary.safeSteps, 5)
        XCTAssertTrue(LinkFileSystem.isBroken(paths[0]))
        for path in paths[1...2] { try fm.removeItem(atPath: path) }
        try Data("retain".utf8).write(to: URL(fileURLWithPath: paths[1]))
        try fm.createDirectory(atPath: paths[2], withIntermediateDirectories: false)
        try Data().write(to: URL(fileURLWithPath: paths[3] + ".missing"))
        let receipt = await LinkExecutor().apply(plan, force: true)
        XCTAssertEqual(receipt.status, .partial)
        XCTAssertEqual(receipt.results.filter { $0.status == .failed }.count, 3)
        XCTAssertEqual(try String(contentsOfFile: paths[1], encoding: .utf8), "retain")
        XCTAssertTrue(fm.fileExists(atPath: paths[2]))
        XCTAssertEqual(try LinkFileSystem.rawTarget(paths[3]), paths[3] + ".missing")
        XCTAssertTrue(LinkFileSystem.isBroken(paths[4]))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: bin.path).contains("broken"))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains("package"))
    }

    func testSwitchGuardsWholeSequenceAndRecordsActualCommands() async throws {
        let root = try temporary()
        let runner = BrewRunner(info: info)
        let planner = LinkPlanner(analyzer: analyzer(root, runner: runner))
        let executor = LinkExecutor(runner: runner)
        let plan = try await planner.switchFormula("node@22")
        XCTAssertEqual(plan.steps.map(\.target), ["node", "other", "node@22"])
        XCTAssertEqual(plan.steps.map(\.safety), [.caution, .caution, .blocked])
        let blocked = await executor.apply(plan)
        XCTAssertEqual(blocked.status, .blocked)
        XCTAssertEqual(blocked.results.map(\.status), [.skipped, .skipped, .blocked])
        let before = await runner.mutations
        XCTAssertTrue(before.isEmpty)
        let receipt = await executor.apply(plan, force: true)
        XCTAssertEqual(receipt.status, .succeeded)
        let commands = await runner.mutations
        XCTAssertEqual(commands, [["unlink", "node"], ["unlink", "other"], ["link", "--force", "--overwrite", "node@22"]])
        let executables = await runner.executables
        XCTAssertEqual(Set(executables), [root.appendingPathComponent("brew/bin/brew").path])
        let normal = try await planner.switchFormula("node@20")
        XCTAssertEqual(normal.steps.map(\.arguments), [["unlink", "node"], ["link", "--overwrite", "node@20"]])
        let failure = BrewRunner(failOn: "unlink")
        let interrupted = await LinkExecutor(runner: failure).apply(normal)
        XCTAssertEqual(interrupted.results.map(\.status), [.failed, .skipped])
        do { _ = try await planner.switchFormula("absent"); XCTFail("Expected missing formula") }
        catch { XCTAssertTrue(error.localizedDescription.contains("not installed")) }
    }

    func testRelinkBoundariesAndTraversal() async throws {
        let root = try temporary()
        let scope = root.appendingPathComponent("scope"), outside = root.appendingPathComponent("outside")
        let new = root.appendingPathComponent("new")
        for dir in [scope.appendingPathComponent(".git"), scope.appendingPathComponent("nested"), outside, new] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data().write(to: new.appendingPathComponent("hit"))
        for (name, raw) in [("match", "/old/hit"), ("nested/exact", "/old"), ("boundary", "/old2/hit"),
                            ("relative", "old/hit"), (".git/ignore", "/old/hit"), (".zshrc", "/old/hit")] {
            try fm.createSymbolicLink(atPath: scope.appendingPathComponent(name).path, withDestinationPath: raw)
        }
        try fm.createSymbolicLink(atPath: outside.appendingPathComponent("escape").path, withDestinationPath: "/old/hit")
        try fm.createSymbolicLink(atPath: scope.appendingPathComponent("outside").path, withDestinationPath: outside.path)
        let plan = try LinkPlanner.relink(from: "/old/", to: new.path, scopes: [scope.path, scope.appendingPathComponent("nested").path])
        XCTAssertEqual(plan.summary.safeSteps, 2)
        let receipt = await LinkExecutor().apply(plan)
        XCTAssertEqual(receipt.status, .succeeded)
        for (name, raw) in [("match", new.path + "/hit"), ("nested/exact", new.path), ("boundary", "/old2/hit"),
                            ("relative", "old/hit"), (".git/ignore", "/old/hit"), (".zshrc", "/old/hit")] {
            XCTAssertEqual(try LinkFileSystem.rawTarget(scope.appendingPathComponent(name).path), raw)
        }
        XCTAssertEqual(try LinkFileSystem.rawTarget(outside.appendingPathComponent("escape").path), "/old/hit")
        let rootPrefix = try LinkPlanner.relink(from: "/", to: new.path, scopes: [outside.path])
        XCTAssertEqual(rootPrefix.steps.first?.arguments, ["/old/hit", new.path + "/old/hit"])
        let toRoot = try LinkPlanner.relink(from: "/old", to: "/", scopes: [outside.path])
        XCTAssertEqual(toRoot.steps.first?.arguments, ["/old/hit", "/hit"])
        XCTAssertThrowsError(try LinkPlanner.relink(from: "/", to: new.path, scopes: ["/"]))
    }

    func testApplyRefusesRedirectedParentEvenWhenLinkTextMatches() async throws {
        let root = try temporary()
        let scope = root.appendingPathComponent("scope")
        let outside = root.appendingPathComponent("outside")
        for dir in [scope, outside] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: dir.appendingPathComponent("link").path, withDestinationPath: "/old")
        }
        let repair = try await LinkPlanner(analyzer: analyzer(root)).repair(scopes: [scope.path])
        let relink = try LinkPlanner.relink(from: "/old", to: root.path, scopes: [scope.path])
        try fm.moveItem(at: scope, to: root.appendingPathComponent("original"))
        try fm.createSymbolicLink(atPath: scope.path, withDestinationPath: outside.path)
        for plan in [repair, relink] {
            let receipt = await LinkExecutor().apply(plan, force: true)
            XCTAssertEqual(receipt.status, .failed)
            XCTAssertEqual(try LinkFileSystem.rawTarget(outside.appendingPathComponent("link").path), "/old")
        }
    }

    func testRelinkMissingAndStaleInputsCleanUpTemporaryLink() async throws {
        let dir = try temporary()
        let path = dir.appendingPathComponent("link").path, new = dir.appendingPathComponent("new").path
        try fm.createSymbolicLink(atPath: path, withDestinationPath: "/old")
        func plan(allow: Bool = false) throws -> OperationPlanDocument {
            try LinkPlanner.relink(from: "/old", to: new, scopes: [dir.path], allowMissing: allow)
        }
        let blocked = try plan()
        XCTAssertEqual(blocked.steps.first?.reasons, ["New symlink target does not exist"])
        let refused = await LinkExecutor().apply(blocked)
        XCTAssertEqual(refused.status, .blocked)
        XCTAssertEqual(try LinkFileSystem.rawTarget(path), "/old")
        try Data().write(to: URL(fileURLWithPath: new))
        let stale = try plan()
        try fm.removeItem(atPath: new)
        let failed = await LinkExecutor().apply(stale)
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(try LinkFileSystem.rawTarget(path), "/old")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), ["link"])
        let allowed = try plan(allow: true)
        XCTAssertEqual(allowed.steps.first?.safety, .caution)
        let receipt = await LinkExecutor().apply(allowed)
        XCTAssertEqual(receipt.status, .succeeded)
        XCTAssertEqual(try LinkFileSystem.rawTarget(path), new)
        try fm.removeItem(atPath: path)
        try Data("retain".utf8).write(to: URL(fileURLWithPath: path))
        let replaced = await LinkExecutor().apply(allowed)
        XCTAssertEqual(replaced.status, .failed)
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "retain")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), ["link"])
    }
}
