import Foundation

struct ParsedPackageList {
    var entries: [(name: String, version: String)] = []
    var skipped = 0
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
    let toolFinder: @Sendable (String) -> URL?

    var executablePath: String? { toolFinder(tool)?.path }

    func scan(
        id: String, displayName: String, arguments: [String], requiresZeroExit: Bool = false,
        rootArguments: [String]? = nil, relativePath: (String, String) -> String = { name, _ in name },
        parse: (CommandResult) -> ParsedPackageList?
    ) async -> PackageScanResult {
        let start = ProcessInfo.processInfo.systemUptime
        guard let executablePath else {
            return .notInstalled(providerID: id, displayName: displayName)
        }
        let environment = ToolLocator.packageFinderEnvironment
        let output = await runner.run(executable: executablePath, arguments: arguments, environment: environment)
        func failed(_ message: String) -> PackageScanResult {
            .failed(
                providerID: id, displayName: displayName, error: message,
                scanDuration: ProcessInfo.processInfo.systemUptime - start, executablePath: executablePath
            )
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

        var warnings: [String] = []
        if code != 0 { warnings.append(exitMessage) }
        if output.incomplete { warnings.append("\(tool) output may be incomplete") }
        if list.skipped > 0 { warnings.append("Skipped \(list.skipped) malformed entries") }

        var root: String?
        if !list.entries.isEmpty, let rootArguments {
            let result = await runner.run(executable: executablePath, arguments: rootArguments, environment: environment)
            if result.reason == .exit, result.exitCode == 0, !result.incomplete,
                let path = String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                path.hasPrefix("/"), !path.contains(where: \.isNewline)
            {
                root = path
            }
        }
        let packages = list.entries.sorted { lhs, rhs in
            (lhs.name.lowercased(), lhs.name, lhs.version) < (rhs.name.lowercased(), rhs.name, rhs.version)
        }.map { name, version in
            Package(
                name: name, version: version, providerID: id,
                installPath: root.map {
                    URL(fileURLWithPath: $0, isDirectory: true)
                        .appendingPathComponent(relativePath(name, version), isDirectory: true).path
                }
            )
        }
        return PackageScanResult(
            providerID: id, displayName: displayName, status: .ok, packages: packages,
            scanDuration: ProcessInfo.processInfo.systemUptime - start,
            warning: warnings.isEmpty ? nil : warnings.joined(separator: ". "),
            isComplete: !output.incomplete && list.skipped == 0, executablePath: executablePath
        )
    }
}
