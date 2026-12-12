import Foundation

struct ParsedPackageList {
    struct Entry {
        let name: String
        let version: String
        var location: String? = nil
        var isDefaultGem = false
    }

    var entries: [Entry] = []
    var skipped = 0
}

extension ParsedPackageList.Entry {
    init?(versionedHeader: Substring, location: String? = nil) {
        let fields = versionedHeader.split(whereSeparator: \.isWhitespace)
        guard fields.count == 2, fields[1].first == "v", fields[1].count > 1 else { return nil }
        self.init(name: String(fields[0]), version: String(fields[1].dropFirst()), location: location)
    }
}

extension CommandResult {
    fileprivate var incomplete: Bool { stdoutTruncated || outputMayBeIncomplete }

    // A size limit can cut a version or a UTF-8 character in half.
    func parseLines(_ parse: (Substring, inout ParsedPackageList) -> Void) -> ParsedPackageList? {
        var bytes = stdout[...]
        if incomplete, let last = bytes.last, last != 0x0A, last != 0x0D {
            let end = bytes.lastIndex { $0 == 0x0A || $0 == 0x0D } ?? bytes.startIndex
            bytes = bytes[..<end]
        }
        guard let text = String(data: bytes, encoding: .utf8) else { return nil }
        var list = ParsedPackageList()
        for line in text.split(whereSeparator: \.isNewline) {
            parse(line, &list)
        }
        // A failed command with only stderr provides no evidence of an empty installation.
        if exitCode != 0 && list.entries.isEmpty && (list.skipped > 0 || text.allSatisfy(\.isWhitespace)) {
            return nil
        }
        return list
    }

    // Foundation accepts a trailing comma in an object or array even in its standard JSON mode.
    var jsonOutput: Any? {
        var inString = false
        var escaped = false
        var afterComma = false
        for byte in stdout {
            if inString {
                if escaped { escaped = false }
                else if byte == 0x5C { escaped = true }
                else if byte == 0x22 { inString = false }
                continue
            }
            switch byte {
            case 0x20, 0x09, 0x0D, 0x0A: continue
            case 0x5D, 0x7D:
                if afterComma { return nil }
            case 0x22: inString = true
            default: break
            }
            afterComma = byte == 0x2C
        }
        return try? JSONSerialization.jsonObject(with: stdout)
    }
}

struct ProviderCommand: Sendable {
    let tool: String
    let runner: any CommandRunning
    let discoverer: any EnvironmentDiscovering

    init(tool: String, runner: any CommandRunning, discoverer: any EnvironmentDiscovering) {
        self.tool = tool
        self.runner = runner
        self.discoverer = discoverer
    }

    init(tool: String, runner: any CommandRunning, toolFinder: @escaping @Sendable (String) -> URL?) {
        self.init(tool: tool, runner: runner, discoverer: SingleEnvironmentDiscoverer(tool: tool, toolFinder: toolFinder))
    }

    var executablePath: String? { discoverer.primaryExecutablePath }

    func scan(
        options: ScanOptions = ScanOptions(), id: String, displayName: String, arguments: [String],
        requiresZeroExit: Bool = false, rootArguments: [String]? = nil,
        relativePath: (ParsedPackageList.Entry, URL) -> String? = { entry, _ in entry.name },
        parse: (CommandResult) -> ParsedPackageList?
    ) async -> PackageScanResult {
        let start = ProcessInfo.processInfo.systemUptime
        let candidates = discoverer.discover(options: options)
        guard let first = candidates.first else { return .notInstalled(providerID: id, displayName: displayName) }

        var results: [EnvironmentScanResult] = []
        var npmRoots = Set<String>()
        for candidate in candidates {
            let envStart = ProcessInfo.processInfo.systemUptime
            var environment = ToolLocator.packageFinderEnvironment
            var auxiliary = rootArguments
            var root: String?
            if tool == "npm" {
                let bin = URL(fileURLWithPath: candidate.executablePath).deletingLastPathComponent().path
                let path = environment["PATH"] ?? ""
                if !candidate.isActive && path.components(separatedBy: ":").first != bin {
                    environment["PATH"] = bin + ":" + path
                }
                // Check shared global roots before listing, including empty and failed installations.
                if candidates.count > 1, let arguments = auxiliary {
                    root = await readRoot(candidate.executablePath, arguments: arguments, environment: environment)
                    auxiliary = nil
                    if let root, !npmRoots.insert(URL(fileURLWithPath: root).resolvingSymlinksInPath().path).inserted {
                        continue
                    }
                }
            }

            let output = await runner.run(executable: candidate.executablePath, arguments: arguments, environment: environment)
            let scan = parsedOutput(output, requiresZeroExit: requiresZeroExit, parse: parse)
            if scan.status == .ok, let auxiliary, tool != "uv" || scan.list.entries.contains(where: { $0.location == nil }) {
                root = await readRoot(candidate.executablePath, arguments: auxiliary, environment: environment)
            }
            var found = candidate
            if tool == "brew", let root {
                found = DiscoveredEnvironment(
                    label: candidate.label, kind: .homebrew, executablePath: candidate.executablePath,
                    rootPath: root, isActive: candidate.isActive, homeDir: candidate.homeDir,
                    arch: candidate.arch, brewPrefix: root
                )
            }
            let normalizer = found.normalizer
            let packages = scan.list.entries.map { entry in
                let installPath = entry.location ?? root.flatMap {
                    let directory = URL(fileURLWithPath: $0, isDirectory: true)
                    return relativePath(entry, directory).map { directory.appendingPathComponent($0).path }
                }
                let identity = PackageIdentity.make(
                    providerID: id, name: entry.name, version: entry.version,
                    normalizedPath: normalizer.normalize(installPath ?? found.rootPath), arch: found.arch
                )
                var package = Package(
                    name: entry.name, version: entry.version, providerID: id, installPath: installPath,
                    environmentId: found.id, environmentLabel: found.label,
                    fingerprint: identity.instanceFingerprint, instanceId: identity.canonicalKey
                )
                package.isDefaultGem = entry.isDefaultGem
                return package
            }.sorted(by: Self.packageOrder)
            results.append(EnvironmentScanResult(
                id: found.id, label: found.label, kind: found.kind, executablePath: found.executablePath,
                rootPath: found.rootPath, status: scan.status, packages: packages,
                scanDuration: ProcessInfo.processInfo.systemUptime - envStart, warning: scan.warning, isComplete: scan.complete, isActive: found.isActive
            ))
        }

        let primary = candidates.first(where: \.isActive) ?? first
        return aggregate(results, id: id, displayName: displayName, executable: primary.executablePath, start: start)
    }

    private func aggregate(
        _ results: [EnvironmentScanResult], id: String, displayName: String, executable: String, start: TimeInterval
    ) -> PackageScanResult {
        let successful = results.filter { $0.status == .ok }
        let failed = results.count - successful.count
        let incomplete = successful.filter { !$0.isComplete }.count
        let errors = results.compactMap { result -> String? in
            guard case .failed(let message) = result.status else { return nil }
            return results.count == 1 ? message : "\(result.label): \(message)"
        }
        var warnings = results.compactMap { result in
            result.warning.map { results.count == 1 ? $0 : "\(result.label): \($0)" }
        }
        if !successful.isEmpty && (failed > 0 || incomplete > 0) {
            warnings.insert("\(failed) failed, \(incomplete) incomplete environments", at: 0)
            warnings += errors
        }
        return PackageScanResult(
            providerID: id, displayName: displayName,
            status: successful.isEmpty ? .failed(errors.joined(separator: ". ")) : .ok,
            packages: successful.count == 1 ? successful[0].packages : successful.flatMap(\.packages).sorted(by: Self.packageOrder),
            scanDuration: ProcessInfo.processInfo.systemUptime - start,
            warning: warnings.isEmpty ? nil : warnings.joined(separator: ". "),
            isComplete: failed == 0 && incomplete == 0, executablePath: executable, environments: results
        )
    }

    private static func packageOrder(_ lhs: Package, _ rhs: Package) -> Bool {
        (lhs.name.lowercased(), lhs.version, lhs.name, lhs.environmentId ?? "", lhs.installPath ?? "", lhs.instanceId ?? "")
        < (rhs.name.lowercased(), rhs.version, rhs.name, rhs.environmentId ?? "", rhs.installPath ?? "", rhs.instanceId ?? "")
    }

    private func readRoot(_ executable: String, arguments: [String], environment: [String: String]) async -> String? {
        let result = await runner.run(executable: executable, arguments: arguments, environment: environment)
        guard result.reason == .exit, result.exitCode == 0, !result.incomplete,
            let path = String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
            path.hasPrefix("/"), !path.contains(where: \.isNewline) else { return nil }
        return path
    }

    private func parsedOutput(
        _ output: CommandResult, requiresZeroExit: Bool, parse: (CommandResult) -> ParsedPackageList?
    ) -> (status: PackageScanResult.Status, list: ParsedPackageList, warning: String?, complete: Bool) {
        func failed(_ message: String) -> (PackageScanResult.Status, ParsedPackageList, String?, Bool) {
            (.failed(message), ParsedPackageList(), nil, false)
        }
        switch output.reason {
        case .startFailed: return failed("Could not start \(tool)")
        case .timeout: return failed("\(tool) timed out")
        case .signal(let number): return failed("\(tool) terminated by signal \(number)")
        case .exit: break
        }
        guard let code = output.exitCode else { return failed("Missing exit code from \(tool)") }
        let diagnostic = String(decoding: output.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let exitMessage = "\(tool) exited with code \(code)" + (diagnostic.isEmpty ? "" : ": \(diagnostic)")
        if requiresZeroExit && code != 0 { return failed(exitMessage) }
        let parsed = parse(output)
        guard parsed != nil || output.incomplete else {
            return failed(code == 0 ? "Invalid \(tool) list output" : exitMessage)
        }
        let list = parsed ?? ParsedPackageList()
        var warnings = [String]()
        if code != 0 { warnings.append(exitMessage) }
        if output.incomplete { warnings.append("\(tool) output may be incomplete") }
        if list.skipped > 0 { warnings.append("Skipped \(list.skipped) malformed entries") }
        return (.ok, list, warnings.isEmpty ? nil : warnings.joined(separator: ". "), !output.incomplete && list.skipped == 0)
    }
}
