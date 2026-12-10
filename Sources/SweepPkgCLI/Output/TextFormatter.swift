import Foundation
import SweepPkgCore

enum TextFormatter {
    static func providers(_ providers: [ProviderAvailability]) -> String {
        table([["ID", "NAME", "AVAILABLE", "EXECUTABLE"]] + providers.map {
            [$0.id, $0.displayName, $0.available ? "yes" : "no", $0.executablePath ?? "-"]
        })
    }

    static func packages(_ providers: [ProviderScanRecord]) -> String {
        table([["PROVIDER", "ENVIRONMENT", "NAME", "VERSION"]] + providers.flatMap { provider in
            provider.packages.map { package in
                let label = provider.environments?.first { $0.id == package.environmentId }?.label
                return [provider.id, label ?? package.environmentId ?? "-", package.name, package.version]
            }
        })
    }

    static func diagnostics(_ provider: ProviderScanRecord) -> [String] {
        if provider.status != .notInstalled, let environments = provider.environments, !environments.isEmpty {
            return environments.compactMap { environment in
                let name = providerName(provider.id, environment: environment.id)
                if environment.status == .failed {
                    return "\(name): scan failed: \(singleLine(environment.error ?? "Scan failed"))"
                }
                if environment.status == .ok, let warning = environment.warning {
                    return "\(name): warning: \(singleLine(warning))"
                }
                return nil
            }
        }
        switch provider.status {
        case .notInstalled: return ["\(provider.id): not installed"]
        case .failed:
            guard let error = provider.error else { preconditionFailure("Missing scan failure message") }
            return ["\(provider.id): scan failed: \(singleLine(error))"]
        case .ok:
            guard let warning = provider.warning else { return [] }
            return ["\(provider.id): warning: \(singleLine(warning))"]
        }
    }

    private static func providerName(_ provider: String, environment: String?) -> String {
        guard let environment else { return provider }
        return "\(provider) [\(environment)]"
    }

    private static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    static func diff(_ diff: DiffDocument) -> String {
        var rows: [[String]] = []
        for kind in [PackageChange.Kind.added, .removed, .changed] {
            for change in diff.changes where change.kind == kind {
                let before = change.before.joined(separator: ", ")
                let after = change.after.joined(separator: ", ")
                let name = providerName(change.provider, environment: change.environment)
                switch kind {
                case .added: rows.append(["+ " + name, change.name, after])
                case .removed: rows.append(["- " + name, change.name, before])
                case .changed: rows.append(["~ " + name, change.name, "\(before) -> \(after)"])
                }
            }
        }
        for change in diff.dependencyChanges ?? [] {
            let name = providerName(change.provider, environment: change.environment)
            let deltas = change.added.map { "+" + $0 } + change.removed.map { "-" + $0 }
            rows.append(["~ " + name, change.name, "deps: " + deltas.joined(separator: ", ")])
        }
        for problem in diff.incomparable {
            let name = providerName(problem.provider, environment: problem.environment)
            rows.append(["? " + name, "\(problem.reason.rawValue) (\(problem.side.rawValue))"])
        }
        return rows.isEmpty ? "no changes" : table(rows)
    }

    static func deps(_ document: DepsDocument) -> String {
        func names(_ values: [String]) -> String {
            values.isEmpty ? "none" : values.joined(separator: ", ")
        }
        if let query = document.query, let matches = document.matches {
            if matches.isEmpty { return "No matching package found for '\(query)'." }
            return matches.map { match in
                """
                \(providerName(match.provider, environment: match.environment))  \(match.name)  \(match.version)
                  Direct dependencies: \(names(match.directDependencies))
                  Transitive dependencies: \(names(match.transitiveDependencies))
                  Unresolved dependencies: \(names(match.unresolvedDependencies))
                  Direct dependents: \(names(match.directDependents))
                  Transitive dependents: \(names(match.transitiveDependents))
                  Safe to remove: \(match.isSafeToRemove ? "yes" : "no")
                """
            }.joined(separator: "\n\n")
        }
        let summary = document.summary
        let rows = (document.leaves ?? []).map {
            [$0.provider, $0.environmentLabel ?? $0.environment ?? "-", $0.name, $0.version, names($0.directDependencies)]
        }
        return "\(summary.leafCount) top-level packages, \(summary.totalPackages) packages, \(summary.totalEdges) dependency edges\n"
            + table([["PROVIDER", "ENVIRONMENT", "NAME", "VERSION", "DIRECT DEPENDENCIES"]] + rows)
    }

    static func duplicates(_ document: DuplicatesDocument) -> String {
        guard !document.groups.isEmpty else { return "No duplicate packages found." }
        return document.groups.map { group in
            let rows = group.instances.map {
                [$0.provider, $0.environmentLabel ?? $0.environment ?? "-", $0.version, $0.installPath ?? "-"]
            }
            return "\(group.normalizedName)  \(group.kind.rawValue)  \(group.reason.rawValue)\n"
                + table([["PROVIDER", "ENVIRONMENT", "VERSION", "INSTALL PATH"]] + rows)
        }.joined(separator: "\n\n")
    }

    static func doctor(_ document: DoctorDocument) -> String {
        let summary = document.summary
        if document.issues.isEmpty {
            return "No broken paths found (checked \(summary.checkedPackages) packages, \(summary.checkedEnvironments) environments)."
        }
        return table([["ISSUE", "PROVIDER", "ENVIRONMENT", "NAME", "VERSION", "PATH"]] + document.issues.map {
            [$0.issue.rawValue, $0.provider, $0.environment ?? "-", $0.name ?? "-", $0.version ?? "-", $0.path]
        })
    }

    static func size(_ document: SizeDocument) -> String {
        func bytes(_ count: Int64?) -> String {
            guard let count else { return "-" }
            guard count >= 1000 else { return "\(count) B" }
            var value = Double(count)
            for unit in ["KB", "MB", "GB", "TB", "PB", "EB"] {
                value /= 1000
                if value < 1000 { return String(format: "%.1f %@", value, unit) }
            }
            preconditionFailure("Int64 byte count exceeds exabyte range")
        }
        let providers = table([["PROVIDER", "PACKAGES", "SIZE"]] + document.byProvider.map {
            [$0.provider, String($0.packageCount), bytes($0.totalBytes)]
        })
        let packages = table([["PROVIDER", "ENVIRONMENT", "NAME", "VERSION", "OWN", "EXCLUSIVE", "SHARED", "CLOSURE"]]
            + document.packages.map {
                [$0.provider, $0.environmentLabel ?? $0.environment ?? "-", $0.name, $0.version,
                 bytes($0.ownBytes), bytes($0.exclusiveBytes), bytes($0.sharedBytes), bytes($0.closureBytes)]
            })
        return "\(providers)\n\n\(packages)\n\nTotal (deduplicated): \(bytes(document.summary.totalBytes))"
    }

    private static func table(_ rows: [[String]]) -> String {
        // The final cell runs to the end of its line, even on shorter diff rows.
        var widths: [Int] = []
        for row in rows {
            for (index, cell) in row.dropLast().enumerated() {
                if widths.count == index { widths.append(0) }
                widths[index] = max(widths[index], cell.count)
            }
        }
        return rows.map { row in
            row.enumerated().map { index, cell in
                index == row.count - 1 ? cell : cell + String(repeating: " ", count: widths[index] - cell.count + 2)
            }.joined()
        }.joined(separator: "\n")
    }
}
