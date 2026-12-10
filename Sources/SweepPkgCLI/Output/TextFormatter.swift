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
        for problem in diff.incomparable {
            let name = providerName(problem.provider, environment: problem.environment)
            rows.append(["? " + name, "\(problem.reason.rawValue) (\(problem.side.rawValue))"])
        }
        return rows.isEmpty ? "no changes" : table(rows)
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
