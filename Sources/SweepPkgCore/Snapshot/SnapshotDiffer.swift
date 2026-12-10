public enum SnapshotDiffer {
    /// Pass the original CLI paths so the references preserve the caller's spelling.
    public static func compare(
        before: SnapshotDocument, after: SnapshotDocument, beforeFile: String, afterFile: String,
        generatedAt: String = SweepPkgJSON.timestamp()
    ) -> DiffDocument {
        var changes = [PackageChange]()
        var incomparable = [IncomparableProvider]()
        var seen = Set<String>()
        for id in before.scope + after.scope where seen.insert(id).inserted {
            guard before.scope.contains(id), after.scope.contains(id) else {
                incomparable.append(.init(
                    provider: id, reason: .notInScope, side: before.scope.contains(id) ? .after : .before, detail: nil
                ))
                continue
            }
            let old = before.providers.first { $0.id == id }
            let new = after.providers.first { $0.id == id }
            guard let old, let new, old.status != .failed, new.status != .failed else {
                incomparable.append(problem(id, .scanFailed, before: failure(old), after: failure(new)))
                continue
            }
            guard old.complete && new.complete else {
                incomparable.append(problem(
                    id, .incomplete, before: old.complete ? nil : old.warning ?? "Incomplete scan",
                    after: new.complete ? nil : new.warning ?? "Incomplete scan"
                ))
                continue
            }
            guard old.status == new.status else {
                incomparable.append(.init(provider: id, reason: .availabilityChanged, side: .both, detail: nil))
                continue
            }
            if old.status == .notInstalled { continue }
            guard old.executablePath == new.executablePath else {
                incomparable.append(.init(
                    provider: id, reason: .executableChanged, side: .both,
                    detail: "before: \(old.executablePath ?? "(unknown)"), after: \(new.executablePath ?? "(unknown)")"
                ))
                continue
            }
            changes += packageChanges(id, before: old.packages, after: new.packages)
        }
        return DiffDocument(
            generatedAt: generatedAt, tool: ToolInfo(),
            before: SnapshotReference(file: beforeFile, generatedAt: before.generatedAt),
            after: SnapshotReference(file: afterFile, generatedAt: after.generatedAt),
            summary: DiffSummary(
                added: changes.count { $0.kind == .added }, removed: changes.count { $0.kind == .removed },
                changed: changes.count { $0.kind == .changed }, incomparable: incomparable.count
            ),
            changes: changes, incomparable: incomparable
        )
    }

    private static func failure(_ record: ProviderScanRecord?) -> String? {
        guard let record else { return "Missing provider record" }
        return record.status == .failed ? record.error ?? "Scan failed" : nil
    }

    private static func problem(
        _ id: String, _ reason: IncomparableProvider.Reason, before: String?, after: String?
    ) -> IncomparableProvider {
        switch (before, after) {
        case let (before?, after?):
            .init(provider: id, reason: reason, side: .both, detail: "before: \(before), after: \(after)")
        case let (before?, nil):
            .init(provider: id, reason: reason, side: .before, detail: before)
        case let (nil, after?):
            .init(provider: id, reason: reason, side: .after, detail: after)
        case (nil, nil):
            preconditionFailure("A reported scan problem must affect at least one side")
        }
    }

    private static func versionsByName(_ packages: [PackageRecord]) -> [String: Set<String>] {
        var versions = [String: Set<String>]()
        for package in packages {
            versions[package.name, default: []].insert(package.version)
        }
        return versions
    }

    private static func packageChanges(
        _ id: String, before: [PackageRecord], after: [PackageRecord]
    ) -> [PackageChange] {
        let old = versionsByName(before)
        let new = versionsByName(after)
        let names = Set(old.keys).union(new.keys).sorted { ($0.lowercased(), $0) < ($1.lowercased(), $1) }
        return names.compactMap { name in
            let previous = old[name] ?? []
            let current = new[name] ?? []
            guard previous != current else { return nil }
            let kind: PackageChange.Kind
            if previous.isEmpty { kind = .added }
            else if current.isEmpty { kind = .removed }
            else { kind = .changed }
            return PackageChange(
                kind: kind, provider: id, name: name, before: previous.sorted(), after: current.sorted()
            )
        }
    }
}
