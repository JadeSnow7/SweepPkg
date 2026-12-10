import Foundation

public struct DependencyCollector: Sendable {
    private let runner: any CommandRunning

    public init(runner: any CommandRunning = ProcessRunner(config: .packageFinder)) {
        self.runner = runner
    }

    public func collect(for results: [PackageScanResult]) async -> DependencyCollectionResult {
        var collected = [String: PackageDependencyInfo]()
        var warnings = [String]()
        var pipDirectories = [String: [Package]]()

        for result in results where !result.packages.isEmpty {
            switch result.providerID {
            case "homebrew_formula", "gem":
                do {
                    let records: [NameVersion: PackageDependencyInfo]
                    if result.providerID == "homebrew_formula" {
                        let data = try await commandOutput(result, ["info", "--json=v2", "--installed"])
                        records = try brewRecords(data)
                    } else {
                        let data = try await commandOutput(result, ["dependency", "--local"])
                        records = try gemRecords(data, packages: result.packages)
                    }
                    for package in result.packages {
                        if let record = records[NameVersion(name: package.name, version: package.version)] {
                            collected[package.analysisKey] = record
                        } else {
                            warnings.append("\(result.providerID): no dependency metadata for \(package.name) \(package.version)")
                        }
                    }
                } catch {
                    warnings.append("\(result.providerID): \(error.localizedDescription)")
                }
            case "pip", "npm":
                for package in result.packages {
                    guard let path = package.installPath else {
                        warnings.append("\(result.providerID): missing install path for \(package.name)")
                        continue
                    }
                    if result.providerID == "pip" {
                        pipDirectories[path, default: []].append(package)
                    } else {
                        let file = URL(fileURLWithPath: path).appendingPathComponent("package.json")
                        do {
                            collected[package.analysisKey] = try npmRecord(at: file)
                        } catch {
                            warnings.append("npm: \(file.path): \(error.localizedDescription)")
                        }
                    }
                }
            default: continue
            }
        }

        for (path, packages) in pipDirectories {
            do {
                try collectPip(at: path, packages: packages, collected: &collected, warnings: &warnings)
            } catch {
                warnings.append("pip: \(path): \(error.localizedDescription)")
            }
        }
        return DependencyCollectionResult(byInstanceId: collected, warnings: warnings.sorted())
    }

    private func commandOutput(_ scan: PackageScanResult, _ arguments: [String]) async throws -> Data {
        guard let path = scan.executablePath else { throw MetadataError("missing executable path") }
        let output = await runner.run(executable: path, arguments: arguments, environment: ToolLocator.packageFinderEnvironment)
        switch output.reason {
        case .startFailed: throw MetadataError("could not start \(path)")
        case .signal(let number): throw MetadataError("\(path) terminated by signal \(number)")
        case .timeout: throw MetadataError("\(path) timed out")
        case .exit: break
        }
        guard output.exitCode == 0 else {
            let detail = String(decoding: output.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw MetadataError("\(path) exited with code \(output.exitCode.map(String.init) ?? "unknown") \(detail)")
        }
        guard !output.stdoutTruncated, !output.outputMayBeIncomplete else {
            throw MetadataError("\(path) returned incomplete output")
        }
        return output.stdout
    }
}

private struct MetadataError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

private struct NameVersion: Hashable {
    let name: String
    let version: String
}

private struct BrewInfo: Decodable {
    struct Formula: Decodable {
        struct Installation: Decodable {
            struct Dependency: Decodable {
                let fullName: String
                let declaredDirectly: Bool?
            }
            let version: String
            let installedOnRequest: Bool?
            let runtimeDependencies: [Dependency]?
        }
        let name: String
        let dependencies: [String]
        let installed: [Installation]
    }
    let formulae: [Formula]
}

private func brewRecords(_ data: Data) throws -> [NameVersion: PackageDependencyInfo] {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let info = try decoder.decode(BrewInfo.self, from: data)
    var records = [NameVersion: PackageDependencyInfo]()
    for formula in info.formulae {
        for installation in formula.installed {
            let names: [String]
            if let runtime = installation.runtimeDependencies, !runtime.isEmpty {
                names = runtime.filter { $0.declaredDirectly == true }.map(\.fullName)
            } else {
                names = formula.dependencies
            }
            records[NameVersion(name: formula.name, version: installation.version)] = PackageDependencyInfo(
                directDependencies: names.compactMap { $0.split(separator: "/").last.map(String.init) },
                installedOnRequest: installation.installedOnRequest
            )
        }
    }
    return records
}

private func gemRecords(_ data: Data, packages: [Package]) throws -> [NameVersion: PackageDependencyInfo] {
    guard let text = String(data: data, encoding: .utf8) else { throw MetadataError("invalid UTF-8 in gem output") }
    var headers = [String: NameVersion]()
    for package in packages {
        headers["\(package.name)-\(package.version)"] = NameVersion(name: package.name, version: package.version)
    }
    var dependencies = [NameVersion: [String]]()
    var current: NameVersion?
    for line in text.split(whereSeparator: \.isNewline) {
        if line.hasPrefix("Gem ") {
            let header = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
            current = headers[header]
            if current == nil, let hyphen = header.lastIndex(of: "-") {
                current = NameVersion(name: String(header[..<hyphen]), version: String(header[header.index(after: hyphen)...]))
            }
            if let current, dependencies[current] == nil { dependencies[current] = [] }
        } else if line.first?.isWhitespace == true {
            if let current, !line.contains(", development)"), let name = line.split(whereSeparator: \.isWhitespace).first {
                dependencies[current, default: []].append(String(name))
            }
        } else {
            current = nil
        }
    }
    return dependencies.mapValues { PackageDependencyInfo(directDependencies: $0) }
}

private func npmRecord(at file: URL) throws -> PackageDependencyInfo {
    let data = try Data(contentsOf: file)
    try StrictJSON.validateTokens(in: data)
    guard let manifest = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw MetadataError("expected a package object")
    }
    guard let value = manifest["dependencies"] else { return PackageDependencyInfo(directDependencies: []) }
    guard let dependencies = value as? [String: Any] else { throw MetadataError("expected a dependencies object") }
    return PackageDependencyInfo(directDependencies: Array(dependencies.keys))
}

private struct PipMetadata {
    let name: String
    let version: String?
    let info: PackageDependencyInfo

    init(file: URL) throws {
        let text = try String(contentsOf: file, encoding: .utf8)
        var headers = [(key: String, value: String)]()
        text.enumerateLines { line, stop in
            if line.isEmpty {
                stop = true
                return
            }
            if line.first?.isWhitespace == true, !headers.isEmpty {
                headers[headers.count - 1].value += " " + line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                headers.append((line[..<colon].lowercased(), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
            }
        }
        guard let name = headers.first(where: { $0.key == "name" })?.value, !name.isEmpty else {
            throw MetadataError("missing Name header")
        }
        self.name = PackageNameNormalizer.pep503(name)
        version = headers.first(where: { $0.key == "version" })?.value
        info = PackageDependencyInfo(directDependencies: headers.compactMap { header in
            guard header.key == "requires-dist" else { return nil }
            return Self.requirementName(header.value)
        })
    }

    private static func requirementName(_ value: String) -> String? {
        let requirement = value.trimmingCharacters(in: .whitespaces)
        let fields = requirement.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
        // Quoted marker values such as sys_platform == "extra" are literals, not the extra identifier.
        if fields.count == 2, fields[1].matches(of: /"[^"]*"|'[^']*'|\bextra\b/).contains(where: { $0.output == "extra" }) {
            return nil
        }
        let name = fields[0].prefix { !$0.isWhitespace && !"[<>=!~(@".contains($0) }
        return name.isEmpty ? nil : PackageNameNormalizer.pep503(String(name))
    }
}

private func collectPip(
    at path: String, packages: [Package], collected: inout [String: PackageDependencyInfo], warnings: inout [String]
) throws {
    let entries = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil)
    var metadata = [String: [PipMetadata]]()
    for entry in entries where entry.lastPathComponent.lowercased().hasSuffix(".dist-info") {
        let file = entry.appendingPathComponent("METADATA")
        do {
            let record = try PipMetadata(file: file)
            metadata[record.name, default: []].append(record)
        } catch {
            warnings.append("pip: \(file.path): \(error.localizedDescription)")
        }
    }
    for (name, instances) in Dictionary(grouping: packages, by: { PackageNameNormalizer.pep503($0.name) }) {
        let records = metadata[name] ?? []
        let uniqueVersion = Set(instances.map(\.version)).count == 1 && records.count == 1
        for package in instances {
            let matches = uniqueVersion ? records : records.filter { $0.version == package.version }
            if matches.count == 1 {
                collected[package.analysisKey] = matches[0].info
            } else {
                warnings.append("pip: no unique metadata for \(package.name) \(package.version) at \(path)")
            }
        }
    }
}
