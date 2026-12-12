import Foundation
@testable import SweepPkgCore
import Testing

private actor NativeRunner: CommandRunning {
    private(set) var calls = [[String]]()
    func run(executable: String, arguments: [String], environment: [String: String]) -> CommandResult {
        calls.append([executable] + arguments)
        return .init(exitCode: 0, terminationStatus: 0, stdout: Data("done".utf8), stderr: Data(),
                     stdoutTruncated: false, stderrTruncated: false, outputMayBeIncomplete: false, reason: .exit)
    }
}

private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

private func env(_ id: String, _ exe: String, kind: EnvironmentKind = .custom, root: String? = nil,
                 active: Bool = false) -> EnvironmentScanResult {
    .init(id: id, label: id, kind: kind, executablePath: exe, rootPath: root, status: .ok, isActive: active)
}

private func pkg(_ provider: String, _ name: String = "tool", _ version: String = "1", env: String = "env",
                 path: String? = nil) -> Package {
    .init(name: name, version: version, providerID: provider, installPath: path, environmentId: env,
          instanceId: [provider, env, name, version].joined(separator: ":"))
}

private func scan(_ provider: String, _ packages: [Package], _ envs: [EnvironmentScanResult] = []) -> PackageScanResult {
    .init(providerID: provider, displayName: provider, status: .ok, packages: packages,
          executablePath: "/tools/" + provider, environments: envs)
}

private let empty = DependencyCollectionResult(byInstanceId: [:])

struct PackageOperationsTests {
    @Test func sevenNativeProvidersUseExactArgv() async throws {
        let cases: [(String, [String], [String], [String])] = [
            ("homebrew_formula", ["install", "tool"], ["upgrade", "tool"], ["uninstall", "tool"]),
            ("homebrew_cask", ["install", "--cask", "tool"], ["upgrade", "--cask", "tool"], ["uninstall", "--cask", "tool"]),
            ("pip", ["-m", "pip", "install", "tool==2"], ["-m", "pip", "install", "--upgrade", "tool"], ["-m", "pip", "uninstall", "-y", "tool"]),
            ("npm", ["install", "-g", "tool@2"], ["update", "-g", "tool"], ["uninstall", "-g", "tool"]),
            ("cargo", ["install", "tool", "--version", "2"], ["install", "tool"], ["uninstall", "tool"]),
            ("uv_tool", ["tool", "install", "tool==2"], ["tool", "upgrade", "tool"], ["tool", "uninstall", "tool"]),
            ("gem", ["install", "tool", "-v", "2"], ["update", "tool"], ["uninstall", "-x", "tool", "-v", "1"])
        ]
        for (provider, install, upgrade, uninstall) in cases {
            let executable = "/chosen/" + provider
            let planner = PackageOperator(results: [scan(provider, [pkg(provider)], [env("env", executable)])], metadata: empty)
            let plans = try await [planner.plan(.install, name: "tool", provider: provider, version: "2"),
                                   planner.plan(.upgrade, name: "tool"), planner.plan(.uninstall, name: "tool")]
            #expect(plans.map { $0.steps.first?.arguments } == [install, upgrade, uninstall])
            #expect(plans.allSatisfy { $0.steps.first?.executable == executable && $0.summary.safeSteps == 1 })
        }
    }

    @Test func invalidInputRejectedBeforeNativeExecution() async {
        let planner = PackageOperator(results: [], metadata: empty)
        for bad in ["", "-rf", " x", "x\ny", "abc\0", "x\t2"] {
            await #expect(throws: OperationInputError.self) { try await planner.plan(.install, name: bad, provider: "npm") }
            await #expect(throws: OperationInputError.self) { try await planner.plan(.install, name: "x", provider: "pip", version: bad) }
        }
        await #expect(throws: OperationInputError.self) { try await planner.plan(.install, name: "x") }
    }

    @Test func ambiguityIsNeverForcedAndInstallRequiresAUniqueEnvironment() async throws {
        let a = env("a", "/a/bin/python3", root: "/a"), b = env("b", "/b/bin/python3", root: "/b")
        let packages = [pkg("pip", env: "a"), pkg("pip", env: "b")]
        let op = PackageOperator(results: [scan("pip", packages, [a, b]), scan("gem", [pkg("gem")])], metadata: empty)
        let plan = try await op.plan(.uninstall, name: "tool")
        #expect(plan.summary.blockedSteps == 1)
        for package in packages + [pkg("gem")] { #expect(plan.steps[0].reasons.joined().contains(package.analysisKey)) }
        let runner = NativeRunner()
        let executor = OperationExecutor(runner: runner, auditor: OperationAuditor { Issue.record("Unexpected snapshot"); return .init(scope: [], providers: []) })
        #expect(try await executor.apply(plan, force: true).status == .blocked)
        #expect(await runner.calls.isEmpty)
        #expect(try await op.plan(.install, name: "x", provider: "pip").summary.blockedSteps == 1)
        for selector in ["b", "/b", "/b/bin/python3"] {
            #expect(try await op.plan(.install, name: "x", provider: "pip", env: selector).steps.first?.executable == b.executablePath)
        }
        #expect(try await op.plan(.uninstall, name: "tool", instanceId: packages[0].analysisKey).steps.first?.executable == a.executablePath)
        let active = env("b", b.executablePath, active: true)
        let activeOp = PackageOperator(results: [scan("pip", packages, [a, active])], metadata: empty)
        #expect(try await activeOp.plan(.install, name: "x", provider: "pip").steps.first?.environmentId == "b")
        let unknown = try await op.plan(.upgrade, name: "tool", provider: "pip", env: "/missing")
        #expect(unknown.steps[0].executable == nil)
    }

    @Test func transitiveDependentsAndRuntimeEnvironmentsBlockExecution() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let home = dir.appendingPathComponent("Cellar/python@3.12/1")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try "home = \(home.path)".write(to: dir.appendingPathComponent("pyvenv.cfg"), atomically: false, encoding: .utf8)
        let py = pkg("homebrew_formula", "python@3.12", path: home.path)
        let mid = pkg("homebrew_formula", "middle"), top = pkg("homebrew_formula", "top")
        let python = scan("pip", [], [env("project", "/copy/python3", kind: .venv, root: dir.path)])
        let op = PackageOperator(results: [scan("homebrew_formula", [py, mid, top]), python], metadata: .init(byInstanceId: [
            mid.analysisKey: .init(directDependencies: [py.name]), top.analysisKey: .init(directDependencies: [mid.name])
        ]))
        let plan = try await op.plan(.uninstall, name: py.name)
        #expect(plan.summary.blockedSteps == 1)
        #expect(Set(plan.steps[0].affectedDependents ?? []) == [mid.analysisKey, top.analysisKey])
        #expect(plan.steps[0].affectedEnvironments == ["project"])
        let runner = NativeRunner()
        let auditor = OperationAuditor(directory: dir.appendingPathComponent("audit")) {
            Issue.record("Unexpected snapshot"); return .init(scope: [], providers: [])
        }
        let executor = OperationExecutor(runner: runner, auditor: auditor)
        #expect(try await executor.apply(plan).status == .blocked)
        #expect(await runner.calls.isEmpty)
        #expect(try await executor.apply(plan, force: true, audit: false).status == .succeeded)
        #expect(await runner.calls == [["/tools/homebrew_formula", "uninstall", py.name]])
        #expect(!FileManager.default.fileExists(atPath: auditor.directory.path))

        try Data(repeating: 42, count: 8192).write(to: home.appendingPathComponent("binary"))
        let orphans = PackageOperator(results: [scan("homebrew_formula", [py, top]), python], metadata: .init(byInstanceId: [
            py.analysisKey: .init(directDependencies: [], installedOnRequest: false),
            top.analysisKey: .init(directDependencies: [], installedOnRequest: true)
        ]))
        let auto = try await orphans.plan(.autoremove)
        #expect(auto.steps[0].arguments == ["autoremove"])
        #expect(auto.steps[0].affectedEnvironments == ["project"])
        #expect(auto.summary.blockedSteps == 1 && auto.summary.estimatedReclaimBytes > 0)
        let unsupported = try await orphans.plan(.autoremove, provider: "cargo")
        #expect(unsupported.steps.isEmpty && !unsupported.warnings.isEmpty)
    }

    @Test func duplicateEvidenceRanksActiveAboveVersionAndProtectsVenvs() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let roots = ["brew", "gem"].map { dir.appendingPathComponent($0) }
        for root in roots {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let file = root.appendingPathComponent("tool")
            try Data(repeating: 42, count: 8192).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let brew = pkg("homebrew_formula", "tool", "2", path: roots[0].path)
        let gem = pkg("gem", "tool", "10", path: roots[1].path)
        let pips = [pkg("pip", env: "a"), pkg("pip", env: "b")]
        let app = pkg("homebrew_formula", "app")
        let results = [scan("pip", pips, [env("a", "/a/python", kind: .venv), env("b", "/b/python", kind: .venv)]),
                       scan("gem", [gem]), scan("homebrew_formula", [brew, app])]
        let graph = DependencyGraph(results: results, metadata: .init(byInstanceId: [
            brew.analysisKey: .init(directDependencies: [], installedOnRequest: true),
            app.analysisKey: .init(directDependencies: ["tool"])
        ]))
        let sizes = await DiskUsageAnalyzer.analyze(results: results, graph: graph)
        let document = DuplicatesDocument(results: results, graph: graph, sizes: sizes,
                                          environment: ["PATH": roots.map(\.path).joined(separator: ":")])
        #expect(document.groups.first?.recommendation?.action == .keepAll)
        #expect(document.groups.first?.recommendation?.reasons.first?.contains("isolated") == true)
        let group = try #require(document.groups.last)
        let advice = try #require(group.recommendation)
        #expect(advice.action == .deduplicate && advice.keepInstanceId == brew.analysisKey)
        #expect(advice.removableInstanceIds == [gem.analysisKey])
        let kept = try #require(group.instances.first { $0.provider == brew.providerID })
        let removable = try #require(group.instances.first { $0.provider == gem.providerID })
        #expect(kept.pathHit == .active && kept.inDegree == 1 && kept.installedOnRequest == true)
        #expect(removable.pathHit == .shadowed && removable.inDegree == 0)
        #expect(removable.ownBytes == removable.exclusiveBytes && advice.reclaimableBytes > 0)
        #expect(advice.reclaimableBytes == removable.exclusiveBytes)
        #expect(advice.suggestedCommands == ["sweep-pkg ops uninstall tool --instance-id " + gem.analysisKey])

        let versions = [pkg("gem", "tool", "2"), pkg("gem", "tool", "10")]
        let one = [scan("gem", versions)]
        let multi = DuplicatesDocument(results: one, graph: .init(results: one, metadata: empty), sizes: nil,
                                       environment: [:])
        #expect(multi.groups[0].recommendation?.keepInstanceId == versions[1].analysisKey)
        #expect(multi.groups[0].recommendation?.removableInstanceIds == [versions[0].analysisKey])
        #expect(multi.groups[0].instances.allSatisfy { $0.pathHit == .notOnPath && $0.ownBytes == nil })

        let pythons = [scan("pip", [pkg("pip", "pip", "24.0", env: "u1"), pkg("pip", "pip", "26.3", env: "hb")],
                            [env("u1", "/uv/python3", kind: .uv), env("hb", "/opt/homebrew/bin/python3", kind: .homebrew)])]
        let isolatedPy = DuplicatesDocument(results: pythons, graph: .init(results: pythons, metadata: empty), sizes: nil, environment: [:])
        #expect(isolatedPy.groups.first?.recommendation?.action == .keepAll)
        #expect(isolatedPy.groups.first?.recommendation?.removableInstanceIds.isEmpty == true)
    }

    @Test func pipLauncherFromRecordOutranksNewerRequestedPackageWithDependents() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let site = root.appendingPathComponent("site"), bin = root.appendingPathComponent("bin")
        let info = site.appendingPathComponent("tool-1.dist-info")
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try "../bin/other-command,,\n".write(to: info.appendingPathComponent("RECORD"), atomically: false, encoding: .utf8)
        let script = bin.appendingPathComponent("other-command")
        try Data().write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let py = pkg("pip", path: site.path)
        let brew = pkg("homebrew_formula", "tool", "99"), app = pkg("homebrew_formula", "app")
        let scans = [scan("pip", [py]), scan("homebrew_formula", [brew, app])]
        let graph = DependencyGraph(results: scans, metadata: .init(byInstanceId: [
            app.analysisKey: .init(directDependencies: ["tool"]),
            brew.analysisKey: .init(directDependencies: [], installedOnRequest: true)
        ]))
        let doc = DuplicatesDocument(results: scans, graph: graph, sizes: nil, environment: ["PATH": bin.path])
        let group = try #require(doc.groups.first)
        #expect(group.instances.first { $0.provider == "pip" }?.pathHit == .active)
        #expect(group.recommendation?.keepInstanceId == py.analysisKey)
        #expect(group.recommendation?.action == .keepAll && group.recommendation?.removableInstanceIds == [])
    }

    @Test func auditStatePathsAndCaptureFailures() async throws {
        enum CaptureError: Error { case unavailable }
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let runner = NativeRunner()
        let snapshot: @Sendable () async throws -> SnapshotDocument = { throw CaptureError.unavailable }
        let home = OperationAuditor(environment: [:], homeDir: dir, snapshot: snapshot)
        #expect(home.directory.path == dir.appendingPathComponent(".local/state/sweep-pkg/audit").path)
        let xdg = OperationAuditor(environment: ["XDG_STATE_HOME": dir.path], snapshot: snapshot)
        #expect(xdg.directory.path == dir.appendingPathComponent("sweep-pkg/audit").path)
        let op = PackageOperator(results: [scan("cargo", [])], metadata: empty)
        let plan = try await op.plan(.install, name: "foo", provider: "cargo")
        await #expect(throws: CaptureError.self) { try await OperationExecutor(runner: runner, auditor: xdg).apply(plan) }
        #expect(await runner.calls.isEmpty)
        let interrupted = OperationAuditor(directory: dir) {
            guard await runner.calls.isEmpty else { throw CaptureError.unavailable }
            return .init(scope: [], providers: [])
        }
        let receipt = try await OperationExecutor(runner: runner, auditor: interrupted).apply(plan)
        #expect(receipt.status == .partial && receipt.results[0].status == .succeeded)
        #expect(receipt.warnings.contains { $0.contains("After snapshot failed") })
        let run = try #require(try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: run.path)) == ["before.json", "receipt.json"])
    }

    @Test func auditSnapshotsAndRotation() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let runner = NativeRunner()
        let folder = dir.appendingPathComponent("audit")
        let auditor = OperationAuditor(environment: ["SWEEP_PKG_STATE_DIR": dir.path], retention: 2) {
            let count = await runner.calls.count
            let packages = (0..<count).map { pkg("cargo", "added-\($0)") }
            let result = scan("cargo", packages, [env("env", "/tools/cargo")])
            return .init(scope: ["cargo"], providers: [ProviderScanRecord(result)])
        }
        #expect(auditor.directory.path == folder.path)
        let op = PackageOperator(results: [scan("cargo", [])], metadata: empty)
        let executor = OperationExecutor(runner: runner, auditor: auditor)
        var dirs = [String]()
        for _ in 0..<3 {
            let plan = try await op.plan(.install, name: "foo", provider: "cargo")
            if dirs.isEmpty { #expect(!FileManager.default.fileExists(atPath: folder.path)) }
            let receipt = try await executor.apply(plan)
            let audit = try #require(receipt.audit)
            #expect(receipt.status == .succeeded && receipt.operationId == plan.operationId)
            #expect(audit.diffSummary.added == 1 && audit.diffSummary.removed == 0 && audit.diffSummary.incomparable == 0)
            let before = try SnapshotStore.load(from: URL(fileURLWithPath: audit.beforeSnapshot))
            let after = try SnapshotStore.load(from: URL(fileURLWithPath: audit.afterSnapshot))
            #expect(before.providers[0].packages.count + 1 == after.providers[0].packages.count)
            #expect(try Data(contentsOf: URL(fileURLWithPath: audit.receiptFile)) == SweepPkgJSON.encode(receipt))
            dirs.append(audit.auditDir)
        }
        #expect(!FileManager.default.fileExists(atPath: dirs[0]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
        let plan = try await op.plan(.install, name: "foo", provider: "cargo")
        #expect(try await executor.apply(plan, audit: false).audit == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }
}
