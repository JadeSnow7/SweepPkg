import Foundation
import SweepPkgCore
import Testing

private struct Fixture {
    let home: URL

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func executable(_ relativePath: String) throws -> URL {
        let file = home.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    func venv(_ path: String, base: URL) throws -> URL {
        let root = home.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("pyvenv.cfg"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("bin/python3"), withDestinationURL: base)
        return root
    }

    func python(_ env: [String: String] = [:], searchPaths: [String] = []) -> PythonEnvironmentDiscoverer {
        PythonEnvironmentDiscoverer(environment: env, homeDir: home.path, arch: "test-arch",
                                    searchPaths: searchPaths, systemCondaBase: nil)
    }

    func options(_ paths: [URL], multiple: Bool = true) -> ScanOptions {
        ScanOptions(includeMultipleEnvironments: multiple, extraEnvironmentPaths: paths.map(\.path), workingDirectory: home.path)
    }
}

private actor EnvironmentRunner: CommandRunning {
    struct Call: Sendable {
        let executable: String
        let arguments: [String]
        let path: String?
    }

    private(set) var calls: [Call] = []
    let response: @Sendable (String, [String]) -> (Int32, String)

    init(response: @escaping @Sendable (String, [String]) -> (Int32, String)) {
        self.response = response
    }

    func run(executable: String, arguments: [String], environment: [String: String]) async -> CommandResult {
        calls.append(Call(executable: executable, arguments: arguments, path: environment["PATH"]))
        let (code, text) = response(executable, arguments)
        return CommandResult(
            exitCode: code, terminationStatus: nil, stdout: Data(text.utf8), stderr: Data(),
            stdoutTruncated: false, stderrTruncated: false, outputMayBeIncomplete: false, reason: .exit
        )
    }
}

struct EnvironmentDiscoveryTests {
    @Test func sharedPythonKeepsDistinctVenvsAndCollapsesRootAliases() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let base = try fixture.executable("python/bin/python3")
        let first = try fixture.venv("one", base: base)
        let project = fixture.home.appendingPathComponent("project")
        let second = try fixture.venv("project/.venv", base: base)
        let alias = fixture.home.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: first)
        let third = try fixture.venv("three", base: base)
        let direct = third.appendingPathComponent("bin/python3")
        let found = fixture.python().discover(options: fixture.options([first, alias, project, direct]))
        #expect(found.map(\.rootPath) == [first, second, third].map { $0.resolvingSymlinksInPath().path })
        #expect(found.map(\.kind) == [.venv, .venv, .venv])
        #expect(found.contains { $0.label == "venv (project/.venv)" })
        #expect(Set(found.map(\.id)).count == 3)
    }

    @Test func distinctPythonInterpretersSharingAPrefixKeepStableIDsAndLabels() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let first = try fixture.executable("shared/bin/python3.11")
        let second = try fixture.executable("shared/bin/python3.12")
        let bin = first.deletingLastPathComponent()
        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("python3"), withDestinationURL: first)
        let discoverer = fixture.python(["PATH": bin.path], searchPaths: [bin.path])
        let options = fixture.options([])
        let found = discoverer.discover(options: options)
        let root = bin.deletingLastPathComponent().resolvingSymlinksInPath().path
        #expect(found.map(\.rootPath) == [root, root])
        #expect(Set(found.map(\.id)).count == 2)
        #expect(Set(found.map(\.label)).count == 2)
        for (candidate, interpreter) in zip(found, [first, second]) {
            #expect(candidate.label.contains(interpreter.lastPathComponent))
        }
        let explicit = fixture.python().discover(options: fixture.options([second, first]))
        #expect(found.map(\.id) == Array(explicit.map(\.id).reversed()))
        #expect(found.map(\.label) == Array(explicit.map(\.label).reversed()))
    }

    @Test func currentOnlyAndDiscoveryPriority() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let base = try fixture.executable("base/bin/python3")
        let active = try fixture.venv("active", base: base)
        let conda = try fixture.executable("miniconda3/bin/python3")
        let project = try fixture.venv(".venv", base: base)
        let explicit = try fixture.venv("extra", base: base)
        let fixed = try fixture.executable("fixed/python3.12")
        _ = try fixture.executable("fixed/python3.12-config")
        _ = try fixture.executable("unlisted/nested/bin/python3")
        let discoverer = fixture.python([
            "VIRTUAL_ENV": active.path, "CONDA_PREFIX": fixture.home.appendingPathComponent("miniconda3").path,
            "PATH": base.deletingLastPathComponent().path,
        ], searchPaths: [fixed.deletingLastPathComponent().path])
        #expect(discoverer.primaryExecutablePath == base.path)
        let options = fixture.options([explicit])
        let found = discoverer.discover(options: options)
        #expect(found.map(\.executablePath) == [
            active.appendingPathComponent("bin/python3").path, conda.path, base.path,
            explicit.appendingPathComponent("bin/python3").path, project.appendingPathComponent("bin/python3").path, fixed.path,
        ])
        #expect(found.map(\.kind) == [.venv, .conda, .custom, .venv, .venv, .custom])
        let current = discoverer.discover(options: fixture.options([explicit], multiple: false))
        #expect(current.map(\.executablePath) == [base.path] && current.first?.isActive == true)
    }

    @Test func onlyExplicitPythonKeepsDistinctVenvsAndSkipsDiscovery() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let base = try fixture.executable("base/bin/python3")
        let active = try fixture.venv("active", base: base)
        let conda = try fixture.executable("miniconda3/bin/python3")
        _ = try fixture.venv(".venv", base: base)
        _ = try fixture.executable(".pyenv/versions/3.13/bin/python3")
        let fixed = try fixture.executable("search/python3")
        let one = try fixture.venv("one/.venv", base: base)
        let two = try fixture.venv("two", base: base)
        let python = fixture.python(["PATH": base.deletingLastPathComponent().path, "VIRTUAL_ENV": active.path,
                                     "CONDA_PREFIX": conda.deletingLastPathComponent().deletingLastPathComponent().path],
                                    searchPaths: [fixed.deletingLastPathComponent().path])
        let options = ScanOptions(extraEnvironmentPaths: ["one", "one/.venv/bin/python3", "two"],
                                  onlyExplicitEnvironments: true, workingDirectory: fixture.home.path)
        let found = python.discover(options: options)
        #expect(found.map(\.rootPath) == [one, two].map { $0.resolvingSymlinksInPath().path })
        #expect(found.map(\.kind) == [.venv, .venv])
    }

    @Test func onlyExplicitNodeSkipsPathManagersAndSearchDirectories() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let active = try fixture.executable("active/bin/npm")
        _ = try fixture.executable(".nvm/versions/node/v20/bin/npm")
        let fixed = try fixture.executable("search/npm")
        let explicit = try fixture.executable("project/bin/npm")
        let node = NodeEnvironmentDiscoverer(environment: ["PATH": active.deletingLastPathComponent().path],
                                             homeDir: fixture.home.path, searchPaths: [fixed.deletingLastPathComponent().path])
        let options = ScanOptions(extraEnvironmentPaths: ["project", "project/bin/npm"],
                                  onlyExplicitEnvironments: true, workingDirectory: fixture.home.path)
        #expect(node.discover(options: options).map(\.executablePath) == [explicit.path])
    }

    @Test func managerDirectoriesAreClassifiedEvenWhenActive() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let pythonInstalls: [(String, EnvironmentKind)] = [
            ("py/versions/3.12.3", .pyenv), ("uv/cpython-3.13.0-platform", .uv), ("miniforge3/envs/analysis", .conda),
            (".local/share/mise/installs/python/3.11", .mise), (".asdf/installs/python/3.10", .asdf),
        ]
        let pythons = try pythonInstalls.map { try fixture.executable($0.0 + "/bin/python3") }
        _ = try fixture.venv(".cache/pypoetry/virtualenvs/analysis", base: pythons[0])
        let python = fixture.python(["PATH": pythons[0].deletingLastPathComponent().path,
                                     "PYENV_ROOT": fixture.home.appendingPathComponent("py").path,
                                     "UV_PYTHON_INSTALL_DIR": fixture.home.appendingPathComponent("uv").path])
        let found = python.discover(options: fixture.options([]))
        #expect(found.map(\.kind) == pythonInstalls.map(\.1) + [.venv])
        #expect(Array(found.map(\.label).prefix(3)) == ["pyenv 3.12.3", "uv 3.13.0", "conda analysis"])

        let nodeInstalls: [(String, EnvironmentKind)] = [
            ("nvm/versions/node/v20", .nvm), ("fnm/node-versions/v21/installation", .fnm),
            ("Library/Application Support/fnm/node-versions/v22/installation", .fnm),
            ("volta/tools/image/node/v23", .volta), (".local/share/mise/installs/node/24", .mise), (".asdf/installs/nodejs/25", .asdf),
        ]
        let npms = try nodeInstalls.map { try fixture.executable($0.0 + "/bin/npm") }
        let node = NodeEnvironmentDiscoverer(environment: [
            "PATH": npms[0].deletingLastPathComponent().path, "NVM_DIR": fixture.home.appendingPathComponent("nvm").path,
            "FNM_DIR": fixture.home.appendingPathComponent("fnm").path, "VOLTA_HOME": fixture.home.appendingPathComponent("volta").path,
        ], homeDir: fixture.home.path, searchPaths: [])
        #expect(node.discover(options: fixture.options([])).map(\.kind) == nodeInstalls.map(\.1))
        #expect(node.discover(options: fixture.options([npms[1]], multiple: false)).map(\.executablePath) == [npms[0].path])
    }

    @Test(arguments: [true, false])
    func pipIdentitiesAreStableAcrossScans(withLocation: Bool) async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let base = try fixture.executable("base/bin/python3")
        let roots = try ["a", "b"].map { try fixture.venv($0, base: base) }
        let runner = EnvironmentRunner { executable, _ in
            let root = URL(fileURLWithPath: executable).deletingLastPathComponent().deletingLastPathComponent().path
            let location = withLocation ? #","location":"\#(root)/lib/site-packages""# : ""
            return (0, #"[{"name":"numpy","version":"2.1.0"\#(location)}]"#)
        }
        let scanner = PackageScanner(providers: [PipProvider(runner: runner, discoverer: fixture.python())])
        let options = fixture.options(roots)
        let first = try #require(await scanner.scan(providerID: "pip", options: options))
        let second = try #require(await scanner.scanAll(options: options).first)
        let third = try #require(await scanner.scan(providerIDs: ["pip"], options: options).first)
        #expect(first.status == .ok && first.isComplete && first.environments.count == 2)
        #expect(first.packages.map(\.name) == ["numpy", "numpy"] && first.packages.map(\.version) == ["2.1.0", "2.1.0"])
        #expect(first.packages.compactMap(\.installPath).count == (withLocation ? 2 : 0))
        #expect(Set(first.packages.compactMap(\.environmentId)).count == 2)
        #expect(Set(first.packages.compactMap(\.fingerprint)).count == 2)
        #expect(Set(first.packages.compactMap(\.instanceId)).count == 2)
        #expect(first.packages == second.packages && first.packages == third.packages)
    }

    @Test func partialFailurePreservesSuccessfulPipEnvironment() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let base = try fixture.executable("base/bin/python3")
        let roots = try ["a", "b"].map { try fixture.venv($0, base: base) }
        let runner = EnvironmentRunner { executable, _ in
            executable.hasSuffix("/a/bin/python3") ? (0, #"[{"name":"numpy","version":"2.1.0","location":"relative"}]"#) : (5, "")
        }
        let result = await PipProvider(runner: runner, discoverer: fixture.python()).scan(options: fixture.options(roots))
        #expect(result.status == .ok && !result.isComplete && result.warning?.contains("1 failed") == true)
        #expect(result.packages.map(\.name) == ["numpy"] && result.packages.first?.installPath == nil)
        #expect(result.environments.map(\.status) == [.ok, .failed("python3 exited with code 5")])
        #expect(result.environments.last?.isComplete == false)
    }

    @Test func allFailedPipEnvironmentsReportEachError() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let base = try fixture.executable("base/bin/python3")
        let roots = try ["a", "b"].map { try fixture.venv($0, base: base) }
        let runner = EnvironmentRunner { executable, _ in (executable.hasSuffix("/a/bin/python3") ? 5 : 7, "") }
        let provider = PipProvider(runner: runner, discoverer: fixture.python())
        let result = await provider.scan(options: fixture.options(roots))
        guard case .failed(let error) = result.status else {
            Issue.record("Expected both Python environments to fail")
            return
        }
        #expect(error.contains("code 5") && error.contains("code 7"))
        #expect(result.environments.map(\.status) == [.failed("python3 exited with code 5"), .failed("python3 exited with code 7")])
        #expect(!result.isComplete && result.packages.isEmpty)
        #expect(result.executablePath == roots[0].appendingPathComponent("bin/python3").path)
    }

    @Test(arguments: [true, false])
    func npmUsesMatchingNodeAndDeduplicatesGlobalRoots(sharedRoot: Bool) async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let active = try fixture.executable(".nvm/versions/node/v22/bin/npm")
        let other = try fixture.executable(".nvm/versions/node/v20/bin/npm")
        let alias = fixture.home.appendingPathComponent("alias/bin/npm")
        try FileManager.default.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: other)
        let globals = fixture.home.appendingPathComponent("globals")
        let alternate = fixture.home.appendingPathComponent("alternate")
        try FileManager.default.createDirectory(at: globals, withIntermediateDirectories: true)
        if sharedRoot {
            try FileManager.default.createSymbolicLink(at: alternate, withDestinationURL: globals)
        } else {
            try FileManager.default.createDirectory(at: alternate, withIntermediateDirectories: true)
        }
        let node = NodeEnvironmentDiscoverer(environment: ["PATH": active.deletingLastPathComponent().path],
                                             homeDir: fixture.home.path, searchPaths: [])
        let options = fixture.options([other.deletingLastPathComponent().deletingLastPathComponent(), alias])
        let candidates = node.discover(options: options)
        #expect(candidates.map(\.executablePath) == [active.path, other.path])
        #expect(candidates.map(\.label) == ["nvm v22", "nvm v20"])
        let runner = EnvironmentRunner { executable, arguments in
            if arguments == ["root", "-g"] { return (0, executable == active.path ? globals.path : alternate.path) }
            return (0, #"{"dependencies":{"pnpm":{"version":"10"}}}"#)
        }
        let result = await NpmProvider(runner: runner, discoverer: node).scan(options: options)
        #expect(result.status == .ok && result.isComplete && result.executablePath == active.path)
        #expect(result.environments.map(\.id) == (sharedRoot ? Array(candidates.prefix(1)) : candidates).map(\.id))
        #expect(result.packages.count == (sharedRoot ? 1 : 2))
        #expect(Set(result.packages.compactMap(\.instanceId)).count == result.packages.count)
        let calls = await runner.calls.filter { $0.executable == other.path }
        #expect(calls.map(\.arguments) == (sharedRoot ? [["root", "-g"]] : [["root", "-g"], ["ls", "-g", "--depth=0", "--json"]]))
        #expect(calls.allSatisfy { $0.path?.components(separatedBy: ":").first == other.deletingLastPathComponent().path })
    }
}
