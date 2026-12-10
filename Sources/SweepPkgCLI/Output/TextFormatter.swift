import SweepPkgCore

enum TextFormatter {
    static func providers(_ providers: [ProviderAvailability]) -> String {
        table([["ID", "NAME", "AVAILABLE", "EXECUTABLE"]] + providers.map {
            [$0.id, $0.displayName, $0.available ? "yes" : "no", $0.executablePath ?? "-"]
        })
    }

    static func packages(_ providers: [ProviderScanRecord]) -> String {
        table([["PROVIDER", "NAME", "VERSION"]] + providers.flatMap { provider in
            provider.packages.map { [provider.id, $0.name, $0.version] }
        })
    }

    static func diagnostic(_ provider: ProviderScanRecord) -> String? {
        switch provider.status {
        case .notInstalled: return "\(provider.id): not installed"
        case .failed:
            guard let error = provider.error else { preconditionFailure("Missing scan failure message") }
            return "\(provider.id): scan failed: \(singleLine(error))"
        case .ok: return provider.warning.map { "\(provider.id): warning: \(singleLine($0))" }
        }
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
                switch kind {
                case .added: rows.append(["+ " + change.provider, change.name, after])
                case .removed: rows.append(["- " + change.provider, change.name, before])
                case .changed: rows.append(["~ " + change.provider, change.name, "\(before) -> \(after)"])
                }
            }
        }
        for problem in diff.incomparable {
            rows.append(["? " + problem.provider, "\(problem.reason.rawValue) (\(problem.side.rawValue))"])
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
