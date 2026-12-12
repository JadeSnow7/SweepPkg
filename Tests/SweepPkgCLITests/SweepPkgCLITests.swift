import Foundation
@testable import SweepPkgCLI
import SweepPkgCore
import XCTest

final class SweepPkgCLITests: XCTestCase {
    private let ids = ["homebrew_formula", "homebrew_cask", "npm", "pip", "gem", "cargo", "uv_tool"]
    private let failed = #"^pip \[custom:[0-9a-f]+\]: scan failed: python3 exited with code 23: fixture error second line\n$"#

    private func fixture() throws -> CLIFixture {
        let fixture = try CLIFixture()
        let directory = fixture.directory
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return fixture
    }

    func testTerminalColorPolicyAndStyledTableAlignment() {
        XCTAssertTrue(TerminalStyle.shouldUseColor(isTTY: true, noColorFlag: false, environment: [:]))
        XCTAssertTrue(TerminalStyle.shouldUseColor(isTTY: true, noColorFlag: false, environment: ["NO_COLOR": ""]))
        XCTAssertFalse(TerminalStyle.shouldUseColor(isTTY: false, noColorFlag: false, environment: [:]))
        XCTAssertFalse(TerminalStyle.shouldUseColor(isTTY: true, noColorFlag: true, environment: [:]))
        for environment in [["NO_COLOR": "0"], ["TERM": "dumb"]] {
            XCTAssertFalse(TerminalStyle.shouldUseColor(isTTY: true, noColorFlag: false, environment: environment))
        }
        let style = TerminalStyle(enabled: true)
        let providers = [
            ProviderAvailability(GemProvider(toolFinder: { _ in nil })),
            ProviderAvailability(NpmProvider(toolFinder: { _ in URL(fileURLWithPath: "/bin/npm") })),
        ]
        let styled = TextFormatter.providers(providers, style: style)
        XCTAssertTrue(styled.contains("\u{1B}[1mID"))
        XCTAssertTrue(styled.contains("\u{1B}[32myes"))
        XCTAssertTrue(styled.contains("\u{1B}[2mno"))
        XCTAssertEqual(TerminalStyle.stripANSI(styled), TextFormatter.providers(providers))
        XCTAssertEqual(TerminalStyle.displayWidth("\u{1B}[1;32myes\u{1B}[0m"), 3)
    }

    func testPipedAndNoColorOutputForEveryTextCommand() throws {
        let cli = try fixture()
        let selection = ["--provider", "npm", "--provider", "pip", "--current-env-only"]
        let commands = [["list"], ["search", "type"], ["deps"], ["duplicates"], ["doctor"], ["size"], ["graph"]]
        try SnapshotStore.save(SnapshotDocument(scope: [], providers: []), to: cli.directory.appendingPathComponent("empty"))
        for command in commands.map({ $0 + selection }) + [["providers"], ["snapshot", "diff", "empty", "empty"]] {
            let piped = try cli.run(command)
            let disabled = try cli.run(command + ["--no-color"])
            XCTAssertEqual(piped.status, 0, piped.stderr)
            XCTAssertEqual(disabled.status, 0, disabled.stderr)
            XCTAssertFalse(piped.stdout.contains("\u{1B}["), piped.stdout)
            XCTAssertFalse(piped.stderr.contains("\u{1B}["), piped.stderr)
            XCTAssertEqual(disabled.stdout, piped.stdout)
            XCTAssertEqual(disabled.stderr, piped.stderr)
        }
    }

    func testStrictScanCommandsFinishOutputBeforeFailure() throws {
        let cli = try fixture()
        let flags = ["--current-env-only", "--strict", "--provider", "npm"]
        for command in [["list"], ["search", "type"], ["deps"], ["duplicates"], ["doctor"], ["size"], ["graph"]] {
            let success = try cli.run(command + flags + ["--json"]).jsonObject()
            XCTAssertEqual(success["kind"] as? String, command[0])
            let partial = try cli.run(command + flags + ["--provider", "pip", "--json"])
            XCTAssertEqual(partial.status, 1, partial.stderr)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(partial.stdout.utf8)) as? [String: Any])
            XCTAssertEqual(json["kind"] as? String, command[0])
            XCTAssertTrue(partial.stderr.contains("Re-run without --strict or pass --provider"), partial.stderr)
            if command[0] == "list" || command[0] == "search" {
                let providers = try XCTUnwrap(json["providers"] as? [[String: Any]])
                XCTAssertEqual(providers.compactMap { $0["status"] as? String }, ["ok", "failed"])
            }
        }
        let save = ["snapshot", "save", "partial.json"] + flags
        XCTAssertEqual(try cli.run(save).status, 0)
        let partialSave = try cli.run(save + ["--provider", "pip"])
        XCTAssertEqual(partialSave.status, 1, partialSave.stderr)
        XCTAssertEqual(partialSave.stdout, "")
        XCTAssertTrue(partialSave.stderr.hasPrefix("saved 1 package from 1 provider"))
        let snapshot = try SnapshotStore.load(from: cli.directory.appendingPathComponent("partial.json"))
        XCTAssertEqual(snapshot.providers.map(\.status), [.ok, .failed])
    }

    func testStrictIncompleteScanRetainsSuccessfulPackagesAndWarnings() throws {
        let cli = try fixture()
        let listing = #"{"dependencies":{"typescript":{"version":"5"},"broken":{}}}"#
        try Data(listing.utf8).write(to: cli.directory.appendingPathComponent("npm-list.json"))
        let command = ["list", "--current-env-only", "--provider", "npm"]
        let normal = try cli.run(command)
        let strict = try cli.run(command + ["--strict"])
        XCTAssertEqual(normal.status, 0)
        XCTAssertEqual(strict.status, 1)
        XCTAssertEqual(strict.stdout, normal.stdout)
        XCTAssertTrue(strict.stdout.contains("typescript"))
        XCTAssertTrue(strict.stderr.hasPrefix(normal.stderr + "Strict mode failed:"))
        XCTAssertTrue(normal.stderr.contains("warning: Skipped 1 malformed entries"))
    }

    func testStrictChecksNestedEnvironmentsEvenWhenProviderIsComplete() throws {
        let selection = try ProviderOptions.parse(["--strict"])
        for (status, complete) in [(PackageScanResult.Status.failed("bad env"), true), (.ok, false)] {
            let environment = EnvironmentScanResult(id: "e", label: "e", kind: .custom, executablePath: "/e",
                                                    status: status, isComplete: complete)
            let result = PackageScanResult(providerID: "pip", displayName: "pip", status: .ok, environments: [environment])
            XCTAssertThrowsError(try selection.enforceStrictIfNeeded([result])) { XCTAssertTrue($0 is StrictScanFailure) }
        }
        XCTAssertNoThrow(try selection.enforceStrictIfNeeded([.notInstalled(providerID: "pip", displayName: "pip")]))
    }

    func testProviderSuggestionsAndMissingArgumentHints() throws {
        let cli = try fixture()
        for (input, suggestion) in [("brew", "homebrew_formula or homebrew_cask"), ("uv", "uv_tool"),
                                    ("car", "cargo"), ("crgo", "cargo")] {
            let result = try cli.run(["list", "--provider", input])
            XCTAssertEqual(result.status, 2)
            XCTAssertTrue(result.stderr.contains("Did you mean \(suggestion)?"), result.stderr)
            XCTAssertTrue(result.stderr.contains(ids.joined(separator: ", ")))
        }
        for flags in [["--env-path"], ["--env-path", "missing"]] {
            let result = try cli.run(["list"] + flags)
            XCTAssertEqual(result.status, 2)
            XCTAssertTrue(result.stderr.contains("virtual environment directory, project directory containing .venv/venv, or executable path"))
        }
        XCTAssertTrue(try cli.run([]).stderr.contains("Run 'sweep-pkg --help' for usage."))
    }

    func testVersionAndHelpExitCleanly() throws {
        let cli = try fixture()
        let version = try cli.run(["--version"])
        XCTAssertEqual(version.status, 0)
        XCTAssertEqual(version.stdout, SweepPkgVersion.current + "\n")
        XCTAssertEqual(version.stderr, "")
        let commands = ["providers", "list", "search", "snapshot", "deps", "duplicates", "doctor", "size", "graph", "memory", "worktrees", "artifacts", "caches", "disk", "reclaim", "completion"]
        for command in [[]] + commands.map({ [$0] }) + [["snapshot", "save"], ["snapshot", "diff"]] {
            let result = try cli.run(command + ["--help"])
            XCTAssertEqual(result.status, 0)
            XCTAssertTrue(result.stdout.contains("USAGE: sweep-pkg"))
            if command.isEmpty {
                for name in commands {
                    XCTAssertTrue(result.stdout.contains("\n  \(name) "), "Missing subcommand \(name) in help")
                }
            }
            XCTAssertEqual(result.stderr, "")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testShellCompletionScripts() throws {
        let cli = try fixture()
        for (shell, registration) in [
            ("zsh", "#compdef sweep-pkg"),
            ("bash", "complete -o filenames -F _sweep-pkg sweep-pkg"),
            ("fish", "complete -c 'sweep-pkg'"),
        ] {
            let result = try cli.run(["completion", shell])
            XCTAssertEqual(result.status, 0, result.stderr)
            XCTAssertEqual(result.stderr, "")
            XCTAssertTrue(result.stdout.contains(registration), shell)
            XCTAssertFalse(result.stdout.contains("\u{1B}"), shell)
            for id in ids { XCTAssertTrue(result.stdout.contains(id), "Missing \(id) in \(shell) script") }
        }
    }

    func testUnsupportedCompletionShell() throws {
        let cli = try fixture()
        let result = try cli.run(["completion", "powershell"])
        XCTAssertEqual(result.status, 2)
        XCTAssertEqual(result.stdout, "")
        for value in ["powershell", "zsh", "bash", "fish"] {
            XCTAssertTrue(result.stderr.contains(value), result.stderr)
        }
    }

    func testProvidersOnlyLocateTools() throws {
        let cli = try fixture()
        let result = try cli.run(["providers"])
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stderr, "")
        let tools = ["brew", "brew", "npm", "python3", "gem", "cargo", "uv"]
        let paths = tools.map { cli.directory.appendingPathComponent($0).path }
        let names = ["Homebrew Formulae", "Homebrew Casks", "npm Global", "pip (Python)", "Ruby Gems", "Cargo (Rust)", "uv Tools"]
        let lines = result.stdout.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "ID                NAME               AVAILABLE  EXECUTABLE")
        XCTAssertEqual(lines.count, ids.count + 2)
        for (i, line) in lines.dropFirst().dropLast().enumerated() {
            XCTAssertTrue(line.hasPrefix(ids[i] + "  "))
            XCTAssertTrue(line.contains(names[i]))
            XCTAssertTrue(line.hasSuffix("yes        " + paths[i]))
        }

        let json = try cli.run(["providers", "--json"]).jsonObject()
        XCTAssertEqual(json["schemaVersion"] as? Int, 2)
        XCTAssertEqual(json["kind"] as? String, "providers")
        XCTAssertEqual(json["tool"] as? [String: String], ["name": "sweep-pkg", "version": SweepPkgVersion.current])
        XCTAssertNotNil(json["generatedAt"])
        let providers = try XCTUnwrap(json["providers"] as? [[String: Any]])
        XCTAssertEqual(providers.compactMap { $0["id"] as? String }, ids)
        XCTAssertEqual(providers.compactMap { $0["executablePath"] as? String }, paths)
        XCTAssertEqual(providers.compactMap { $0["available"] as? Bool }, Array(repeating: true, count: ids.count))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testListOrdersVersionsAndSeparatesFailedScans() throws {
        let cli = try fixture()
        let result = try cli.run(["list", "--current-env-only"])
        XCTAssertEqual(result.status, 0)
        XCTAssertNotNil(result.stderr.range(of: failed, options: .regularExpression), result.stderr)
        let npmLabel = "custom (\(cli.directory.lastPathComponent))"
        let rows = result.stdout.split(whereSeparator: \.isNewline).map {
            $0.components(separatedBy: "  ").filter { !$0.isEmpty }.map { $0.trimmingCharacters(in: .whitespaces) }
        }
        XCTAssertEqual(rows, [
            ["PROVIDER", "ENVIRONMENT", "NAME", "VERSION"],
            ["homebrew_formula", "homebrew", "OpenSSL", "10"],
            ["homebrew_formula", "homebrew", "OpenSSL", "2"],
            ["homebrew_formula", "homebrew", "zeta", "1"],
            ["npm", npmLabel, "typescript", "5"],
        ])
        let filtered = try cli.run(["list", "--provider", "npm", "--current-env-only"])
        XCTAssertEqual(filtered.status, 0)
        XCTAssertEqual(filtered.stderr, "")
        let header = "ENVIRONMENT".padding(toLength: npmLabel.count, withPad: " ", startingAt: 0)
        XCTAssertEqual(filtered.stdout, "PROVIDER  \(header)  NAME        VERSION\nnpm       \(npmLabel)  typescript  5\n")
    }

    func testListAndSearchJSONRetainFailedProviders() throws {
        let cli = try fixture()
        let selection = ["--provider", "pip", "--provider", "homebrew_formula", "--provider", "pip"]
        for command in [["list"], ["search", "eNs"]] {
            let json = try cli.run(command + selection + ["--current-env-only", "--json"]).jsonObject()
            XCTAssertEqual(json["kind"] as? String, command.first)
            XCTAssertEqual(json["query"] as? String, command.dropFirst().first)
            let records = try XCTUnwrap(json["providers"] as? [[String: Any]])
            XCTAssertEqual(records.compactMap { $0["id"] as? String }, ["homebrew_formula", "pip"])
            let packages = try XCTUnwrap(records.first?["packages"] as? [[String: String]])
            let expected = command == ["list"] ? ["OpenSSL 10", "OpenSSL 2", "zeta 1"] : ["OpenSSL 10", "OpenSSL 2"]
            XCTAssertEqual(packages.map { "\($0["name"] ?? "") \($0["version"] ?? "")" }, expected)
            XCTAssertEqual(records.last?["status"] as? String, "failed")
            XCTAssertEqual(records.last?["complete"] as? Bool, false)
            XCTAssertTrue((records.last?["error"] as? String)?.contains("fixture error") == true)
            XCTAssertEqual(records.last?["packages"] as? [[String: String]], [])
        }
        let calls = try String(contentsOf: cli.calls, encoding: .utf8).split(whereSeparator: \.isNewline)
        XCTAssertEqual(calls.filter { $0.hasPrefix("python3 ") }.count, 2)
        XCTAssertFalse(calls.contains { $0.contains("--cask") || $0.hasPrefix("npm ") || $0.hasPrefix("gem ") })
    }

    func testSearchTextAndMissingProviderFormatting() throws {
        let result = try fixture().run(["search", "eNs", "--current-env-only"])
        XCTAssertEqual(result.status, 0)
        XCTAssertNotNil(result.stderr.range(of: failed, options: .regularExpression), result.stderr)
        XCTAssertEqual(result.stdout, """
            PROVIDER          ENVIRONMENT  NAME     VERSION
            homebrew_formula  homebrew     OpenSSL  10
            homebrew_formula  homebrew     OpenSSL  2

            """)
        let absent = ProviderScanRecord(.notInstalled(providerID: "gem", displayName: "Ruby Gems"))
        XCTAssertEqual(TextFormatter.diagnostics(absent), ["gem: not installed"])
        XCTAssertEqual(TextFormatter.packages([absent]), "PROVIDER  ENVIRONMENT  NAME  VERSION")
        let unavailable = ProviderAvailability(GemProvider(toolFinder: { _ in nil }))
        XCTAssertEqual(TextFormatter.providers([unavailable]), "ID   NAME       AVAILABLE  EXECUTABLE\ngem  Ruby Gems  no         -")
    }

    func testDiagnosticsReportIndividualEnvironmentsAndFallBackToProvider() {
        let failed = EnvironmentScanResult(
            id: "venv:failed", label: "failed", kind: .venv, executablePath: "/failed/bin/python3",
            status: .failed("first line\nsecond line")
        )
        let warned = EnvironmentScanResult(
            id: "venv:warned", label: "warned", kind: .venv, executablePath: "/warned/bin/python3",
            status: .ok, warning: "first warning\nsecond warning"
        )
        let record = ProviderScanRecord(.init(
            providerID: "pip", displayName: "pip", status: .ok, warning: "aggregate", environments: [failed, warned]
        ))
        XCTAssertEqual(TextFormatter.diagnostics(record), [
            "pip [venv:failed]: scan failed: first line second line",
            "pip [venv:warned]: warning: first warning second warning",
        ])
        let legacyFailure = ProviderScanRecord(.failed(providerID: "pip", displayName: "pip", error: "fixture failure"))
        let legacyWarning = ProviderScanRecord(.init(providerID: "pip", displayName: "pip", status: .ok, warning: "fixture warning"))
        XCTAssertEqual(TextFormatter.diagnostics(legacyFailure), ["pip: scan failed: fixture failure"])
        XCTAssertEqual(TextFormatter.diagnostics(legacyWarning), ["pip: warning: fixture warning"])
    }

    func testMultiEnvironmentScanOptions() throws {
        let cli = try fixture()
        func makeVenv(_ path: String, package: String) throws -> String {
            let root = cli.directory.appendingPathComponent(path, isDirectory: true)
            let bin = root.appendingPathComponent("bin", isDirectory: true)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try Data().write(to: root.appendingPathComponent("pyvenv.cfg"))
            let executable = bin.appendingPathComponent("python3")
            let script = """
                #!/bin/sh
                printf '%s\\n' '[{"name":"\(package)","version":"1"}]'

                """
            try script.write(to: executable, atomically: false, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            return executable.resolvingSymlinksInPath().path
        }
        let local = try makeVenv(".venv", package: "m16-local")
        let explicit = try makeVenv("extra/.venv", package: "m16-extra")
        let executable = try makeVenv("another/venv", package: "m16-another")
        func environments(_ flags: [String]) throws -> [String] {
            let json = try cli.run(["list", "--provider", "pip", "--json"] + flags).jsonObject()
            XCTAssertEqual(json["schemaVersion"] as? Int, 2)
            let providers = try XCTUnwrap(json["providers"] as? [[String: Any]])
            let records = try XCTUnwrap(providers.first?["environments"] as? [[String: Any]])
            return records.compactMap { $0["executablePath"] as? String }.map {
                URL(fileURLWithPath: $0).resolvingSymlinksInPath().path
            }
        }
        XCTAssertEqual(try environments(["--only-env-path", "--env-path", "extra/.venv"]), [explicit])
        XCTAssertTrue(try environments([]).contains(local))
        let withExtras = try environments(["--env-path", "extra", "--env-path", executable])
        XCTAssertTrue(withExtras.contains(explicit))
        XCTAssertTrue(withExtras.contains(executable))
        let active = cli.directory.appendingPathComponent("python3")
        XCTAssertEqual(try environments(["--current-env-only"]), [active.resolvingSymlinksInPath().path])

        let registered = try makeVenv("registered/.venv", package: "registered-package")
        XCTAssertEqual(try cli.run(["env", "add", "registered"]).status, 0)
        XCTAssertTrue(try environments([]).contains(registered))
        XCTAssertFalse(try environments(["--no-registry"]).contains(registered))
        XCTAssertEqual(try environments(["--only-env-path", "--env-path", "extra/.venv"]), [explicit])
        XCTAssertEqual(try environments(["--current-env-only"]), [active.resolvingSymlinksInPath().path])
        func doctorCount(_ flags: [String]) throws -> Int {
            let result = try cli.run(["doctor", "--provider", "pip", "--json"] + flags)
            XCTAssertEqual(result.status, 0)
            XCTAssertTrue(result.stderr.contains("fixture error"))
            let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
            return try XCTUnwrap((document["summary"] as? [String: Any])?["checkedEnvironments"] as? Int)
        }
        XCTAssertEqual(try doctorCount([]), try doctorCount(["--no-registry"]) + 1)

        let result = try cli.run(["snapshot", "save", "current.json", "--provider", "pip", "--current-env-only"])
        XCTAssertEqual(result.status, 0, result.stderr)
        let snapshot = try SnapshotStore.load(from: cli.directory.appendingPathComponent("current.json"))
        XCTAssertEqual(snapshot.schemaVersion, 2)
        XCTAssertEqual(snapshot.providers.first?.environments?.map(\.executablePath), [active.path])
    }

    func testExclusiveScanRejectsInvalidOptionsBeforeScanning() throws {
        let cli = try fixture()
        for (args, message) in [
            (["list", "--only-env-path"], "--only-env-path requires at least one --env-path."),
            (["list", "--only-env-path", "--env-path", ".", "--current-env-only"], "Cannot combine --only-env-path with --current-env-only."),
            (["doctor", "--snapshot", "unused", "--only-env-path", "--env-path", "."], "Cannot combine --snapshot")
        ] {
            let result = try cli.run(args)
            XCTAssertEqual(result.status, 2)
            XCTAssertEqual(result.stdout, "")
            XCTAssertTrue(result.stderr.contains(message), result.stderr)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testListSummaryIncludesCountsAndDiagnostics() throws {
        let cli = try fixture()
        let args = ["list", "--summary", "--current-env-only", "--provider", "homebrew_formula", "--provider", "pip"]
        let json = try cli.run(args + ["--json"]).jsonObject()
        XCTAssertEqual(json["kind"] as? String, "list_summary")
        XCTAssertEqual(json["schemaVersion"] as? Int, 2)
        XCTAssertEqual(json["totalPackages"] as? Int, 3)
        let providers = try XCTUnwrap(json["providers"] as? [[String: Any]])
        XCTAssertEqual(providers.compactMap { $0["packageCount"] as? Int }, [3, 0])
        XCTAssertTrue(providers.allSatisfy { $0["packages"] == nil })
        let environments = try providers.flatMap { try XCTUnwrap($0["environments"] as? [[String: Any]]) }
        XCTAssertEqual(environments.compactMap { $0["packageCount"] as? Int }, [3, 0])
        XCTAssertEqual(environments.compactMap { $0["status"] as? String }, ["ok", "failed"])
        XCTAssertTrue(environments.allSatisfy { $0["packages"] == nil })
        XCTAssertTrue((environments.last?["error"] as? String)?.contains("fixture error") == true)
        let result = try cli.run(args)
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.stderr.contains("fixture error"))
        let rows = result.stdout.split(whereSeparator: \.isNewline).map { $0.split(whereSeparator: \.isWhitespace) }
        XCTAssertEqual(rows, [["PROVIDER", "STATUS", "COMPLETE", "ENVIRONMENTS", "PACKAGES"],
                              ["homebrew_formula", "ok", "true", "1", "3"], ["pip", "failed", "false", "1", "0"]])
    }

    func testSnapshotSavedJSONDescribesFileIncludingFailedProviders() throws {
        let cli = try fixture()
        let file = "./before.json"
        let args = ["snapshot", "save", file, "--current-env-only", "--provider", "npm", "--provider", "pip", "--json"]
        let json = try cli.run(args).jsonObject()
        let snapshot = try SnapshotStore.load(from: cli.directory.appendingPathComponent(file))
        XCTAssertEqual(json["kind"] as? String, "snapshot_saved")
        XCTAssertEqual(json["file"] as? String, file)
        XCTAssertEqual(json["generatedAt"] as? String, snapshot.generatedAt)
        XCTAssertEqual(json["scope"] as? [String], snapshot.scope)
        XCTAssertEqual(json["packageCount"] as? Int, 1)
        XCTAssertEqual(json["providerCount"] as? Int, 2)
        let providers = try XCTUnwrap(json["providers"] as? [[String: Any]])
        XCTAssertEqual(providers.compactMap { $0["id"] as? String }, snapshot.providers.map(\.id))
        XCTAssertEqual(providers.compactMap { $0["status"] as? String }, ["ok", "failed"])
        XCTAssertEqual(providers.compactMap { $0["complete"] as? Bool }, [true, false])
        XCTAssertEqual(providers.compactMap { $0["environmentCount"] as? Int }, [1, 1])
        XCTAssertEqual(providers.compactMap { $0["packageCount"] as? Int }, [1, 0])
        let strict = try cli.run(args + ["--strict"])
        XCTAssertEqual(strict.status, 1)
        XCTAssertTrue(strict.stdout.contains("snapshot_saved"))
        XCTAssertTrue(strict.stderr.hasPrefix("Strict mode failed:"))
    }

    func testSaveAtomicallyReplacesFileAndCountsOnlySuccessfulProviders() throws {
        let cli = try fixture()
        let file = cli.directory.appendingPathComponent("before.json")
        let original = Data("previous contents".utf8)
        try original.write(to: file)
        let reader = try FileHandle(forReadingFrom: file)
        let result = try cli.run([
            "snapshot", "save", "before.json", "--current-env-only", "--provider", "pip", "--provider", "npm", "--provider", "npm",
        ])
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "")
        XCTAssertEqual(result.stderr, "saved 1 package from 1 provider to before.json\n")
        XCTAssertEqual(try reader.readToEnd(), original)
        try reader.close()
        let snapshot = try SnapshotStore.load(from: file)
        XCTAssertEqual(snapshot.kind, "snapshot")
        XCTAssertEqual(snapshot.scope, ["npm", "pip"])
        XCTAssertEqual(snapshot.providers.map(\.status), [.ok, .failed])
        XCTAssertEqual(snapshot.providers.first?.packages.map(\.name), ["typescript"])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: cli.directory.path).contains { $0.hasSuffix(".tmp") })
    }

    func testDiffGroupsTextAndPreservesOriginalPathsInJSON() throws {
        let cli = try fixture()
        func npm(_ packages: [(String, String)]) -> ProviderScanRecord {
            let rows = packages.map {
                Package(name: $0.0, version: $0.1, providerID: "npm", environmentId: "default")
            }
            let environment = EnvironmentScanResult(
                id: "default", label: "default", kind: .default, executablePath: "/bin/npm", status: .ok, packages: rows
            )
            return .init(.init(providerID: "npm", displayName: "npm", status: .ok, packages: rows, environments: [environment]))
        }
        func pip(_ status: PackageScanResult.Status) -> ProviderScanRecord {
            let environment = EnvironmentScanResult(
                id: "venv:deadbeef", label: "venv", kind: .venv, executablePath: "/fixture/bin/python3", status: status
            )
            return .init(.init(providerID: "pip", displayName: "pip", status: status, environments: [environment]))
        }
        let old = SnapshotDocument(scope: ["npm", "pip"], providers: [npm([("beta", "0"), ("alpha", "1")]), pip(.ok)])
        let new = SnapshotDocument(scope: ["npm", "pip"], providers: [
            npm([("gamma", "4"), ("alpha", "2"), ("alpha", "1")]), pip(.failed("fixture failure")),
        ])
        try SnapshotStore.save(old, to: cli.directory.appendingPathComponent("old.json"))
        try SnapshotStore.save(new, to: cli.directory.appendingPathComponent("new.json"))
        let args = ["snapshot", "diff", "./old.json", "new.json"]
        let result = try cli.run(args)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stderr, "")
        let diff = SnapshotDiffer.compare(before: old, after: new, beforeFile: "./old.json", afterFile: "new.json")
        let colored = TextFormatter.diff(diff, style: TerminalStyle(enabled: true))
        for marker in ["\u{1B}[32m+", "\u{1B}[31m-", "\u{1B}[33m~", "\u{1B}[35m?"] {
            XCTAssertTrue(colored.contains(marker))
        }
        XCTAssertEqual(TerminalStyle.stripANSI(colored) + "\n", result.stdout)
        XCTAssertEqual(result.stdout, """
            + npm [default]        gamma  4
            - npm [default]        beta   0
            ~ npm [default]        alpha  1 -> 1, 2
            ? pip [venv:deadbeef]  scan_failed (after)

            """)
        let json = try cli.run(args + ["--json"]).jsonObject()
        XCTAssertEqual(json["kind"] as? String, "diff")
        XCTAssertEqual((json["before"] as? [String: String])?["file"], "./old.json")
        XCTAssertEqual((json["after"] as? [String: String])?["file"], "new.json")
        XCTAssertEqual(json["summary"] as? [String: Int], ["added": 1, "removed": 1, "changed": 1, "incomparable": 1])
        let changes = try XCTUnwrap(json["changes"] as? [[String: Any]])
        XCTAssertEqual(changes.compactMap { $0["kind"] as? String }, ["changed", "removed", "added"])
        XCTAssertEqual(changes.compactMap { $0["environment"] as? String }, ["default", "default", "default"])
        XCTAssertEqual(changes.first?["after"] as? [String], ["1", "2"])
        let problem = (json["incomparable"] as? [[String: String]])?.first
        XCTAssertEqual(problem?["environment"], "venv:deadbeef")
        XCTAssertEqual(problem?["reason"], "scan_failed")
        XCTAssertEqual(problem?["side"], "after")

        let unchanged = try cli.run(["snapshot", "diff", "old.json", "old.json"])
        XCTAssertEqual(unchanged.status, 0)
        XCTAssertEqual(unchanged.stdout, "no changes\n")
        XCTAssertEqual(unchanged.stderr, "")
    }

    func testDiffComparesV1SnapshotWithV2Snapshot() throws {
        let cli = try fixture()
        let save = try cli.run(["snapshot", "save", "v2.json", "--provider", "npm", "--current-env-only"])
        XCTAssertEqual(save.status, 0, save.stderr)
        let modern = try SnapshotStore.load(from: cli.directory.appendingPathComponent("v2.json"))
        let environment = try XCTUnwrap(modern.providers.first?.environments?.first)
        let legacy: [String: Any] = [
            "schemaVersion": 1, "kind": "snapshot", "generatedAt": "2026-12-10T08:00:00Z",
            "tool": ["name": "sweep-pkg", "version": "0.1.0"],
            "host": ["os": "macOS", "osVersion": "13.0", "arch": "arm64"],
            "scope": ["npm"],
            "providers": [[
                "id": "npm", "displayName": "npm Global", "status": "ok", "complete": true, "scanDurationMs": 0,
                "executablePath": environment.executablePath, "packages": [["name": "typescript", "version": "4"]],
            ]],
        ]
        try JSONSerialization.data(withJSONObject: legacy).write(to: cli.directory.appendingPathComponent("v1.json"))
        let args = ["snapshot", "diff", "v1.json", "v2.json"]
        let result = try cli.run(args)
        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(result.stdout, "~ npm [\(environment.id)]  typescript  4 -> 5\n")
        let json = try cli.run(args + ["--json"]).jsonObject()
        XCTAssertEqual(json["schemaVersion"] as? Int, 2)
        XCTAssertEqual(json["kind"] as? String, "diff")
        XCTAssertEqual(json["summary"] as? [String: Int], ["added": 0, "removed": 0, "changed": 1, "incomparable": 0])
        let changes = try XCTUnwrap(json["changes"] as? [[String: Any]])
        XCTAssertEqual(changes.first?["environment"] as? String, environment.id)
        XCTAssertEqual(changes.first?["before"] as? [String], ["4"])
        XCTAssertEqual(changes.first?["after"] as? [String], ["5"])
    }

    func testDependencyQueryAndLeaves() throws {
        let cli = try fixture()
        try cli.installNpmPackages(["app": ["lib": "5", "external": "1"], "lib": ["base": "5"], "base": [:]])
        let args = ["deps", "--provider", "npm", "--current-env-only"]
        let query = try cli.run(args + ["app", "--json"]).jsonObject()
        let match = try XCTUnwrap((query["matches"] as? [[String: Any]])?.first)
        XCTAssertEqual(match["directDependencies"] as? [String], ["lib"])
        XCTAssertEqual(match["transitiveDependencies"] as? [String], ["base", "lib"])
        XCTAssertEqual(match["unresolvedDependencies"] as? [String], ["external"])
        let impact = try cli.run(args + ["base"])
        XCTAssertEqual(impact.status, 0)
        for line in ["Direct dependents: lib", "Transitive dependents: app, lib", "Safe to remove: no"] {
            XCTAssertTrue(impact.stdout.contains(line), impact.stdout)
        }
        for flags in [[], ["--leaves"]] {
            let json = try cli.run(args + flags + ["--json"]).jsonObject()
            XCTAssertEqual((json["leaves"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["app"])
            let text = try cli.run(args + flags)
            XCTAssertTrue(text.stdout.contains("DIRECT DEPENDENCIES"))
            XCTAssertTrue(text.stdout.contains("app"))
        }
        XCTAssertEqual(try cli.run(args + ["unknown"]).stdout, "No matching package found for 'unknown'.\n")
        XCTAssertEqual(try cli.run(args + ["app", "--leaves"]).status, 2)
    }

    func testDuplicateOutput() throws {
        let cli = try fixture()
        let args = ["duplicates", "--current-env-only", "--provider", "homebrew_formula"]
        let json = try cli.run(args + ["--json"]).jsonObject()
        let group = try XCTUnwrap((json["groups"] as? [[String: Any]])?.first)
        XCTAssertEqual(group["normalizedName"] as? String, "openssl")
        XCTAssertEqual(group["reason"] as? String, "multi_version")
        let text = try cli.run(args)
        XCTAssertTrue(text.stdout.contains("openssl  same_ecosystem  multi_version"))
        XCTAssertTrue(text.stdout.contains("INSTALL PATH"))
        XCTAssertEqual(try cli.run(["duplicates", "--provider", "npm", "--current-env-only"]).stdout, "No duplicate packages found.\n")
    }

    func testDoctorLiveAndOffline() throws {
        let cli = try fixture()
        let selection = ["--provider", "npm", "--current-env-only"]
        let live = try cli.run(["doctor", "--json"] + selection).jsonObject()
        XCTAssertEqual(live["source"] as? String, "live")
        XCTAssertEqual((live["summary"] as? [String: Int])?["issueCount"], 0)
        XCTAssertTrue(try cli.run(["doctor"] + selection).stdout.contains("No broken paths found"))
        XCTAssertEqual(try cli.run(["snapshot", "save", "old.json"] + selection).status, 0)
        try FileManager.default.removeItem(at: cli.directory.appendingPathComponent("node_modules/typescript"))
        let args = ["doctor", "--snapshot", "old.json"]
        let json = try cli.run(args + ["--json"]).jsonObject()
        XCTAssertEqual(json["source"] as? String, "snapshot")
        XCTAssertEqual(json["snapshotFile"] as? String, "old.json")
        let issues = try XCTUnwrap(json["issues"] as? [[String: Any]])
        XCTAssertEqual(issues.compactMap { $0["issue"] as? String }, ["missing_install_path"])
        XCTAssertTrue(try cli.run(args).stdout.contains("node_modules/typescript"))
        XCTAssertEqual(try cli.run(["doctor", "--snapshot", "missing"]).status, 1)
        try Data(#"{"schemaVersion":99}"#.utf8).write(to: cli.directory.appendingPathComponent("future"))
        XCTAssertEqual(try cli.run(["doctor", "--snapshot", "future"]).status, 1)
        for flags in [["--provider", "npm"], ["--env-path", "."], ["--current-env-only"], ["--strict"]] {
            XCTAssertEqual(try cli.run(args + flags).status, 2)
        }
    }

    func testSizeTopPreservesSummary() throws {
        let cli = try fixture()
        try cli.installNpmPackages(["app": ["lib": "5"], "lib": [:]])
        try Data(repeating: 65, count: 65536).write(to: cli.directory.appendingPathComponent("node_modules/app/blob"))
        let args = ["size", "--current-env-only", "--provider", "npm"]
        let full = try cli.run(args + ["--json"]).jsonObject()
        let query = try cli.run(args + ["LIB", "--sort", "exclusive", "--json"]).jsonObject()
        XCTAssertEqual(query["query"] as? String, "LIB")
        XCTAssertEqual(query["sortBy"] as? String, "exclusive")
        let matches = try XCTUnwrap(query["packages"] as? [[String: Any]])
        XCTAssertEqual(matches.compactMap { $0["name"] as? String }, ["lib"])
        XCTAssertEqual(matches.first?["exclusiveBytes"] as? Int, 0)
        XCTAssertEqual(query["summary"] as? [String: Int], full["summary"] as? [String: Int])
        XCTAssertEqual(try cli.run(args + ["absent"]).stdout, "No matching package found for 'absent'.\n")
        let top = try cli.run(args + ["--top", "1", "--json"]).jsonObject()
        XCTAssertEqual(top["summary"] as? [String: Int], full["summary"] as? [String: Int])
        XCTAssertEqual((top["summary"] as? [String: Int])?["measuredPackages"], 2)
        XCTAssertEqual((top["packages"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["app"])
        let text = try cli.run(args + ["--top", "1"])
        for field in ["PACKAGES", "EXCLUSIVE", "SHARED", "CLOSURE", "Total (deduplicated)", "KB"] {
            XCTAssertTrue(text.stdout.contains(field), text.stdout)
        }
        // Each numeric cell ends at the same character offset as its heading.
        let tables = text.stdout.components(separatedBy: "\n\n")
        let cellEnd = try NSRegularExpression(pattern: #"\S(?= {2,}|$)"#)
        for (table, numericColumns) in zip(tables, [2, 4]) {
            let ends = table.split(separator: "\n").map { line in
                let row = String(line)
                return cellEnd.matches(in: row, range: NSRange(row.startIndex..., in: row))
                    .map(\.range.location).suffix(numericColumns)
            }
            XCTAssertEqual(ends.count, 2, table)
            XCTAssertEqual(ends.first, ends.last, table)
        }
        XCTAssertEqual(try cli.run(args + ["--top", "0"]).status, 2)
    }

    func testSnapshotDependencyOnlyDiffAndOptOut() throws {
        let cli = try fixture()
        let args = ["--provider", "npm", "--current-env-only"]
        func save(_ file: String, extra: [String] = []) throws -> SnapshotDocument {
            let result = try cli.run(["snapshot", "save", file] + args + extra)
            XCTAssertEqual(result.status, 0, result.stderr)
            return try SnapshotStore.load(from: cli.directory.appendingPathComponent(file))
        }
        try cli.installNpmPackages(["typescript": ["old": "1"]])
        XCTAssertEqual(try save("before").providers.first?.packages.first?.dependencies, ["old"])
        XCTAssertNil(try save("without", extra: ["--no-deps"]).providers.first?.packages.first?.dependencies)
        try cli.installNpmPackages(["typescript": ["new": "1"]])
        _ = try save("after")
        let diff = ["snapshot", "diff", "before", "after"]
        XCTAssertTrue(try cli.run(diff).stdout.contains("typescript  deps: +new, -old"))
        let json = try cli.run(diff + ["--json"]).jsonObject()
        let change = try XCTUnwrap((json["dependencyChanges"] as? [[String: Any]])?.first)
        XCTAssertEqual(change["added"] as? [String], ["new"])
        XCTAssertEqual(change["removed"] as? [String], ["old"])
        XCTAssertEqual((json["changes"] as? [[String: Any]])?.count, 0)
    }

    func testSnapshotErrorsExitOne() throws {
        let cli = try fixture()
        let file = cli.directory.appendingPathComponent("input")
        try SnapshotStore.save(SnapshotDocument(scope: [], providers: []), to: cli.directory.appendingPathComponent("valid"))
        for (content, diagnostic, hint) in [
            (nil, "Cannot read snapshot", "sweep-pkg snapshot save <file>"),
            ("{broken", "Invalid snapshot JSON", "snapshot JSON file created by 'sweep-pkg snapshot save'"),
            (#"{"schemaVersion":99}"#, "Unsupported snapshot schema version", "brew upgrade sweep-pkg"),
            (#"{"schemaVersion":1,"kind":"list"}"#, "Expected document kind 'snapshot'", "snapshot JSON file created by 'sweep-pkg snapshot save'"),
        ] {
            if let content { try Data(content.utf8).write(to: file) }
            let result = try cli.run(["snapshot", "diff", "valid", "input", "--json"])
            XCTAssertEqual(result.status, 1)
            XCTAssertEqual(result.stdout, "")
            XCTAssertTrue(result.stderr.contains(diagnostic), result.stderr)
            XCTAssertTrue(result.stderr.contains(hint), result.stderr)
        }
        let save = try cli.run(["snapshot", "save", "missing/out.json", "--provider", "gem"])
        XCTAssertEqual(save.status, 1)
        XCTAssertEqual(save.stdout, "")
        XCTAssertTrue(save.stderr.contains("Cannot write snapshot"))
        XCTAssertTrue(save.stderr.contains("parent directory exists and is writable"))
    }

    func testMalformedUnknownSnapshotFieldsAreStillInvalidJSON() throws {
        let cli = try fixture()
        let file = cli.directory.appendingPathComponent("snapshot.json")
        let encoded = try SweepPkgJSON.encode(SnapshotDocument(scope: [], providers: []))
        let prefix = String(decoding: encoded, as: UTF8.self).dropLast() + ","
        // Future fields can contain numbers larger than Foundation's fixed numeric types.
        let valid = prefix + #""future":{"number":1e567,"string":",}]"}}"#
        for encoding in [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian] {
            try XCTUnwrap(valid.data(using: encoding)).write(to: file)
            let result = try cli.run(["snapshot", "diff", "snapshot.json", "snapshot.json"])
            XCTAssertEqual(result.status, 0, result.stderr)
        }
        for suffix in ["}", #""future": [1, ]}"#, #""future": {"name":"\q"}}"#, #""future": 01}"#] {
            try Data((prefix + suffix).utf8).write(to: file)
            let result = try cli.run(["snapshot", "diff", "snapshot.json", "snapshot.json"])
            XCTAssertEqual(result.status, 1, suffix)
            XCTAssertEqual(result.stdout, "")
            XCTAssertTrue(result.stderr.contains("Invalid snapshot JSON"))
        }
    }

    func testUsageErrorsExitTwoBeforeScanning() throws {
        let cli = try fixture()
        for args in [[], ["snapshot"], ["unknown"], ["providers", "--unknown"], ["list", "--provider"], ["search"], ["snapshot", "save"],
                     ["snapshot", "diff", "only-one"]] {
            let result = try cli.run(args)
            XCTAssertEqual(result.status, 2, args.description)
            XCTAssertEqual(result.stdout, "")
            XCTAssertTrue(result.stderr.contains("Usage:"))
        }
        for command in [["list"], ["search", "query"], ["snapshot", "save", "out"]] {
            let result = try cli.run(command + ["--provider", "npm", "--provider", "nonexistent"])
            XCTAssertEqual(result.status, 2)
            XCTAssertEqual(result.stdout, "")
            for id in ["nonexistent"] + ids { XCTAssertTrue(result.stderr.contains(id)) }
            let path = cli.directory.appendingPathComponent("does-not-exist").path
            for missing in [path, "does-not-exist"] {
                let invalid = try cli.run(command + ["--env-path", ".", "--env-path", missing])
                XCTAssertEqual(invalid.status, 2)
                XCTAssertEqual(invalid.stdout, "")
                XCTAssertTrue(invalid.stderr.contains("Environment path does not exist: '\(missing)'."))
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("out").path))
    }
}

extension SweepPkgCLITests {
    func testGraphScanAndOfflineDiff() throws {
        let cli = try fixture()
        try cli.installNpmPackages(["editor": ["library": "1"], "library": [:]])
        let flags = ["--provider", "npm", "--current-env-only"]
        let doc = try cli.run(["graph", "--no-size", "--json"] + flags).jsonObject()
        XCTAssertEqual(doc["schemaVersion"] as? Int, 2)
        XCTAssertEqual(doc["kind"] as? String, "graph")
        XCTAssertEqual(doc["mode"] as? String, "live")
        let nodes = try XCTUnwrap(doc["nodes"] as? [[String: Any]])
        XCTAssertEqual(nodes.count, 2)
        XCTAssertNil(nodes.first?["ownBytes"])
        let edges = try XCTUnwrap(doc["edges"] as? [[String: Any]])
        XCTAssertEqual(edges.compactMap { $0["kind"] as? String }, ["depends_on"])
        let measured = try cli.run(["graph", "--json"] + flags).jsonObject()
        let summary = try XCTUnwrap(measured["summary"] as? [String: Any])
        XCTAssertGreaterThan(try XCTUnwrap(summary["totalBytes"] as? Int), 0)
        XCTAssertEqual(try cli.run(["snapshot", "save", "before"] + flags).status, 0)
        try cli.installNpmPackages(["editor": [:], "new": [:]])
        XCTAssertEqual(try cli.run(["snapshot", "save", "after"] + flags).status, 0)
        let calls = try Data(contentsOf: cli.calls)
        let diff = try cli.run(["graph", "--diff", "before", "after", "--json"]).jsonObject()
        XCTAssertEqual(diff["mode"] as? String, "diff")
        let counts = try XCTUnwrap(diff["summary"] as? [String: Int])
        XCTAssertEqual(counts["addedCount"], 1)
        XCTAssertEqual(counts["removedCount"], 1)
        XCTAssertTrue(try cli.run(["graph", "--diff", "before", "after", "--no-color"]).stdout.contains("1 added, 1 removed"))
        XCTAssertEqual(try Data(contentsOf: cli.calls), calls)
    }

    func testGraphRejectsInvalidDiffArgumentsBeforeReading() throws {
        let cli = try fixture()
        for args in [["--diff"], ["--diff", "one"], ["--diff", "one", "two", "three"],
                     ["--diff", "a", "b", "--provider", "npm"], ["--env-path", ".", "--diff", "a", "b"],
                     ["--diff", "a", "b", "--env-path", ".", "--only-env-path"], ["--current-env-only", "--diff", "a", "b"]] {
            let result = try cli.run(["graph"] + args)
            XCTAssertEqual(result.status, 2, "\(args): \(result.stderr)")
            XCTAssertTrue(result.stdout.isEmpty)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testWorktreesOutputAndValidation() throws {
        let cli = try fixture()
        let root = cli.directory.appendingPathComponent("repo")
        let git = try XCTUnwrap(ToolLocator.find("git"))
        let process = Process()
        process.executableURL = git
        process.arguments = ["init", "-q", "-b", "main", root.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let args = ["worktrees", "--root", root.path, "--root", cli.directory.path, "--no-ai-roots", "--max-depth", "0"]
        let doc = try cli.run(args + ["--json"]).jsonObject()
        XCTAssertEqual(doc["schemaVersion"] as? Int, 2)
        XCTAssertEqual(doc["kind"] as? String, "worktrees")
        XCTAssertEqual(doc["staleDaysThreshold"] as? Int, 14)
        XCTAssertEqual((doc["scannedRoots"] as? [String])?.count, 2)
        let entries = try XCTUnwrap(doc["worktrees"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 1)
        let main = try XCTUnwrap(entries.first)
        XCTAssertEqual(main["safety"] as? String, "protected")
        XCTAssertEqual(main["id"] as? String, main["path"] as? String)
        XCTAssertNil(main["suggestedCommand"])
        XCTAssertNil(main["symlinkTarget"])
        let text = try cli.run(args + ["--no-color"])
        XCTAssertEqual(text.status, 0)
        XCTAssertTrue(text.stdout.contains("Git worktrees"))
        XCTAssertTrue(text.stdout.contains("Main repository worktree"))
        XCTAssertFalse(text.stdout.contains("\u{1b}["))
        for option in ["--max-depth", "--stale-days"] {
            let invalid = try cli.run(["worktrees", option, "-1"])
            XCTAssertEqual(invalid.status, 2)
            XCTAssertTrue(invalid.stderr.contains(option + " must be zero or greater"))
        }
    }

    func testMemoryOutputAndValidation() throws {
        let cli = try fixture()
        let document = try cli.run(["memory", "--top", "0", "--json"]).jsonObject()
        XCTAssertEqual(document["schemaVersion"] as? Int, 2)
        XCTAssertEqual(document["kind"] as? String, "memory")
        XCTAssertEqual((document["topProcesses"] as? [[String: Any]])?.count, 0)
        let sample = try cli.run(["memory", "--top", "2", "--json"]).jsonObject()
        let processes = try XCTUnwrap(sample["topProcesses"] as? [[String: Any]])
        XCTAssertEqual(processes.count, 2)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(processes.first?["rssBytes"] as? Int), try XCTUnwrap(processes.last?["rssBytes"] as? Int))
        let text = try cli.run(["memory", "--top", "2", "--no-color"])
        XCTAssertEqual(text.status, 0, text.stderr)
        for label in ["Pressure:", "Swap:", "Active:", "RSS"] { XCTAssertTrue(text.stdout.contains(label)) }
        XCTAssertFalse(text.stdout.contains("\u{1B}["))
        let invalid = try cli.run(["memory", "--top", "-1"])
        XCTAssertEqual(invalid.status, 2)
        XCTAssertTrue(invalid.stdout.isEmpty)
    }
}

extension SweepPkgCLITests {
    func testArtifactsCommand() throws {
        let cli = try fixture()
        try Data().write(to: cli.directory.appendingPathComponent("package.json"))
        let args = ["artifacts", "--root", ".", "--root", ".", "--only-reclaimable", "--stale-days", "0"]
        let document = try cli.run(args + ["--json"]).jsonObject()
        XCTAssertEqual(document["kind"] as? String, "artifacts")
        XCTAssertEqual(document["schemaVersion"] as? Int, 2)
        XCTAssertEqual((document["scannedRoots"] as? [String])?.count, 1)
        let item = try XCTUnwrap((document["artifacts"] as? [[String: Any]])?.first)
        XCTAssertEqual(item["category"] as? String, "build_artifact")
        XCTAssertEqual(item["safety"] as? String, "caution")
        XCTAssertNotNil(item["suggestedCommand"])
        let text = try cli.run(args + ["--no-color"])
        XCTAssertEqual(text.status, 0)
        XCTAssertTrue(text.stdout.contains("No dependency lockfile"))
        XCTAssertFalse(text.stdout.contains("\u{1b}["))
    }

    func testCachesCommand() throws {
        let cli = try fixture()
        let env = ["HOME": cli.directory.path]
        let args = ["caches", "--category", "ai_data", "--include-missing"]
        let document = try cli.run(args + ["--json"], environment: env).jsonObject()
        XCTAssertEqual(document["kind"] as? String, "caches")
        XCTAssertEqual(document["schemaVersion"] as? Int, 2)
        XCTAssertEqual(document["categoryFilter"] as? String, "ai_data")
        let entries = try XCTUnwrap(document["entries"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 11)
        for entry in entries {
            XCTAssertEqual(entry["safety"] as? String, "caution")
            XCTAssertEqual(entry["exists"] as? Bool, false)
            XCTAssertNil(entry["lastModifiedAt"])
        }
        let text = try cli.run(args + ["--no-color"], environment: env)
        XCTAssertEqual(text.status, 0)
        XCTAssertTrue(text.stdout.contains("missing"))
        XCTAssertTrue(text.stdout.contains(".codex/sessions"))
    }

    func testDiskCommand() throws {
        let cli = try fixture()
        let document = try cli.run(["disk", "--max-depth", "0", "--json"]).jsonObject()
        XCTAssertEqual(document["kind"] as? String, "disk")
        XCTAssertEqual(document["schemaVersion"] as? Int, 2)
        let root = try XCTUnwrap(document["root"] as? [String: Any])
        XCTAssertNil(root["children"])
        XCTAssertNil(root["isCollapsedOther"])
        XCTAssertGreaterThan(try XCTUnwrap(root["fileCount"] as? Int), 0)
        let text = try cli.run(["disk", ".", "--top-children", "1", "--no-color"])
        XCTAssertEqual(text.status, 0)
        XCTAssertTrue(text.stdout.contains("other items"))
        XCTAssertTrue(text.stdout.contains("physical"))
    }

    func testDiskAnalysisUsageErrorsExitTwo() throws {
        let cli = try fixture()
        for args in [["artifacts", "--max-depth", "-1"], ["artifacts", "--min-mb", "-1"],
                     ["artifacts", "--min-mb", String(Int64.max)], ["artifacts", "--stale-days", "-1"],
                     ["caches", "--category", "general"], ["disk", "--max-depth", "-1"],
                     ["disk", "--top-children", "0"], ["disk", "--min-percent", "101"],
                     ["disk", "--min-percent", "-0.1"], ["disk", "--min-percent", "nan"]] {
            let result = try cli.run(args)
            XCTAssertEqual(result.status, 2, "\(args): \(result.stderr)")
            XCTAssertTrue(result.stdout.isEmpty)
        }
    }
}

extension SweepPkgCLITests {
    func testReclaimJSONAndText() throws {
        let cli = try fixture()
        let env = ["HOME": cli.directory.path]
        try Data().write(to: cli.directory.appendingPathComponent("package.json"))
        let args = ["reclaim", "--root", ".", "--root", ".", "--no-ai-roots", "--no-packages", "--top", "0"]
        let document = try cli.run(args + ["--json"], environment: env).jsonObject()
        XCTAssertEqual(document["schemaVersion"] as? Int, 2)
        XCTAssertEqual(document["kind"] as? String, "reclaim")
        XCTAssertEqual((document["scannedRoots"] as? [String])?.count, 1)
        let items = try XCTUnwrap(document["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item["source"] as? String, "artifact")
        XCTAssertEqual(item["safety"] as? String, "caution")
        let reasons = try XCTUnwrap(item["reasons"] as? [String])
        let suggestion = try XCTUnwrap(item["suggestedCommand"] as? String)
        let text = try cli.run(args + ["--no-color"], environment: env)
        XCTAssertEqual(text.status, 0, text.stderr)
        for value in ["Safe:", "Caution:", "SOURCE", "artifact", suggestion] + reasons {
            XCTAssertTrue(text.stdout.contains(value), value)
        }
        XCTAssertFalse(text.stdout.contains("\u{1b}["))
        let safe = try cli.run(args + ["--only-safe", "--json"], environment: env).jsonObject()
        XCTAssertEqual((safe["items"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual((safe["summary"] as? [String: Int])?["itemCount"], 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testReclaimRejectsInvalidLimits() throws {
        let cli = try fixture()
        for (option, value) in [("--top", "-1"), ("--min-mb", "-1"), ("--stale-days", "-1"), ("--min-mb", String(Int64.max))] {
            let result = try cli.run(["reclaim", option, value])
            XCTAssertEqual(result.status, 2)
            XCTAssertTrue(result.stdout.isEmpty)
            XCTAssertTrue(result.stderr.contains(option))
        }
    }
}
