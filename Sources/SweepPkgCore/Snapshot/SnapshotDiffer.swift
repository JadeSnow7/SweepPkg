public enum SnapshotDiffer {
    /// Pass the original CLI paths so the references preserve the caller's spelling.
    public static func compare(
        before: SnapshotDocument, after: SnapshotDocument, beforeFile: String, afterFile: String,
        generatedAt: String = SweepPkgJSON.timestamp()
    ) -> DiffDocument {
        var result = Comparison()
        var seen = Set<String>()
        for id in before.scope + after.scope where seen.insert(id).inserted {
            guard before.scope.contains(id), after.scope.contains(id) else {
                result.incomparable.append(.init(
                    provider: id, reason: .notInScope, side: before.scope.contains(id) ? .after : .before, detail: nil
                ))
                continue
            }
            let old = before.providers.first { $0.id == id }
            let new = after.providers.first { $0.id == id }
            guard let old, let new else {
                result.incomparable.append(problem(
                    id, .scanFailed,
                    before: old == nil ? "Missing provider record" : old?.failure,
                    after: new == nil ? "Missing provider record" : new?.failure
                ))
                continue
            }
            result.compare(
                old, new,
                oldEnvironments: before.schemaVersion == 1 ? nil : old.environments,
                newEnvironments: after.schemaVersion == 1 ? nil : new.environments
            )
        }
        let changes = result.changes
        let incomparable = result.incomparable
        return DiffDocument(
            generatedAt: generatedAt, tool: ToolInfo(),
            before: SnapshotReference(file: beforeFile, generatedAt: before.generatedAt),
            after: SnapshotReference(file: afterFile, generatedAt: after.generatedAt),
            summary: DiffSummary(
                added: changes.count { $0.kind == .added }, removed: changes.count { $0.kind == .removed },
                changed: changes.count { $0.kind == .changed }, incomparable: incomparable.count
            ),
            changes: changes, incomparable: incomparable, dependencyChanges: result.dependencyChanges
        )
    }

    private struct Comparison {
        var changes = [PackageChange]()
        var dependencyChanges = [DependencyChange]()
        var incomparable = [IncomparableProvider]()

        mutating func compare(
            _ old: ProviderScanRecord, _ new: ProviderScanRecord,
            oldEnvironments: [EnvironmentScanRecord]?, newEnvironments: [EnvironmentScanRecord]?
        ) {
            let id = old.id
            // M0 reports a failed or partial scan even when availability also changed.
            if oldEnvironments == nil && newEnvironments == nil,
               let issue = scanProblem(id, before: old, after: new) {
                incomparable.append(issue)
                return
            }
            if old.status == .notInstalled || new.status == .notInstalled {
                if old.status != new.status {
                    incomparable.append(.init(provider: id, reason: .availabilityChanged, side: .both, detail: nil))
                }
                return
            }
            switch (oldEnvironments, newEnvironments) {
            case (nil, nil):
                if old.executablePath != new.executablePath {
                    incomparable.append(pathChange(id, before: old.executablePath, after: new.executablePath))
                } else {
                    comparePackages(id, before: old.packages, after: new.packages)
                }
            case let (left?, right?):
                if let issue = scanProblem(id, before: left.isEmpty ? old : nil, after: right.isEmpty ? new : nil) {
                    incomparable.append(issue)
                    return
                }
                compareEnvironments(id, old: old, new: new, left: left, right: right)
            case let (nil, environments?):
                compareMixed(legacy: old, modern: new, environments: environments, legacySide: .before)
            case let (environments?, nil):
                compareMixed(legacy: new, modern: old, environments: environments, legacySide: .after)
            }
        }

        private mutating func compareEnvironments(
            _ id: String, old: ProviderScanRecord, new: ProviderScanRecord,
            left: [EnvironmentScanRecord], right: [EnvironmentScanRecord]
        ) {
            let oldPackages = Dictionary(grouping: old.packages, by: \.environmentId)
            let newPackages = Dictionary(grouping: new.packages, by: \.environmentId)
            var seen = Set<String>()
            for env in left + right where seen.insert(env.id).inserted {
                let before = left.first { $0.id == env.id }
                let after = right.first { $0.id == env.id }
                guard let before, let after else {
                    incomparable.append(.init(
                        provider: id, environment: env.id, reason: .notInScope,
                        side: before == nil ? .before : .after, detail: nil
                    ))
                    continue
                }
                if let issue = scanProblem(id, environment: env.id, before: before, after: after) {
                    incomparable.append(issue)
                } else if before.executablePath != after.executablePath {
                    incomparable.append(pathChange(id, environment: env.id, before: before.executablePath, after: after.executablePath))
                } else {
                    comparePackages(
                        id, environment: env.id, before: oldPackages[env.id] ?? [], after: newPackages[env.id] ?? []
                    )
                }
            }
        }

        private mutating func compareMixed(
            legacy: ProviderScanRecord, modern: ProviderScanRecord,
            environments: [EnvironmentScanRecord], legacySide: IncomparableProvider.Side
        ) {
            let id = legacy.id
            let legacyFirst = legacySide == .before
            if let issue = scanProblem(id, before: legacyFirst ? legacy : nil, after: legacyFirst ? nil : legacy) {
                incomparable.append(issue)
                return
            }
            let matches = environments.filter { $0.executablePath == legacy.executablePath }
            guard matches.count == 1, let match = matches.first else {
                let paths = environments.map(\.executablePath).joined(separator: ", ")
                let modernPaths = paths.isEmpty ? "(no environments)" : paths
                incomparable.append(pathChange(
                    id, before: legacyFirst ? legacy.executablePath : modernPaths,
                    after: legacyFirst ? modernPaths : legacy.executablePath
                ))
                return
            }
            for env in environments {
                if env.id != match.id {
                    incomparable.append(.init(
                        provider: id, environment: env.id, reason: .notInScope, side: legacySide,
                        detail: "Environment not recorded in schemaVersion 1 snapshot"
                    ))
                } else if let issue = scanProblem(id, environment: env.id, before: legacyFirst ? nil : env, after: legacyFirst ? env : nil) {
                    incomparable.append(issue)
                } else {
                    let packages = modern.packages.filter { $0.environmentId == env.id }
                    comparePackages(
                        id, environment: env.id, before: legacyFirst ? legacy.packages : packages,
                        after: legacyFirst ? packages : legacy.packages
                    )
                }
            }
        }

        private mutating func comparePackages(
            _ id: String, environment: String? = nil, before: [PackageRecord], after: [PackageRecord]
        ) {
            let old = Dictionary(grouping: before, by: \.name)
            let new = Dictionary(grouping: after, by: \.name)
            let names = Set(old.keys).union(new.keys).sorted { ($0.lowercased(), $0) < ($1.lowercased(), $1) }
            for name in names {
                let previous = old[name] ?? []
                let current = new[name] ?? []
                let oldVersions = Set(previous.map(\.version))
                let newVersions = Set(current.map(\.version))
                if oldVersions != newVersions {
                    let kind: PackageChange.Kind
                    if previous.isEmpty { kind = .added }
                    else if current.isEmpty { kind = .removed }
                    else { kind = .changed }
                    changes.append(.init(
                        kind: kind, provider: id, environment: environment, name: name,
                        before: oldVersions.sorted(), after: newVersions.sorted()
                    ))
                }
                guard let beforeDeps = collectedDependencies(previous),
                      let afterDeps = collectedDependencies(current), beforeDeps != afterDeps else { continue }
                dependencyChanges.append(.init(
                    provider: id, environment: environment, name: name,
                    added: afterDeps.subtracting(beforeDeps).sorted(), removed: beforeDeps.subtracting(afterDeps).sorted()
                ))
            }
        }

        private func collectedDependencies(_ records: [PackageRecord]) -> Set<String>? {
            let collected = records.compactMap(\.dependencies)
            return collected.isEmpty ? nil : Set(collected.joined())
        }
    }

    private static func pathChange(
        _ id: String, environment: String? = nil, before: String?, after: String?
    ) -> IncomparableProvider {
        .init(
            provider: id, environment: environment, reason: .executableChanged, side: .both,
            detail: "before: \(before ?? "(unknown)"), after: \(after ?? "(unknown)")"
        )
    }

    private static func scanProblem(
        _ id: String, environment: String? = nil, before: (any ScanOutcome)?, after: (any ScanOutcome)?
    ) -> IncomparableProvider? {
        if before?.failure != nil || after?.failure != nil {
            return problem(id, .scanFailed, environment: environment, before: before?.failure, after: after?.failure)
        }
        if before?.incomplete != nil || after?.incomplete != nil {
            return problem(id, .incomplete, environment: environment, before: before?.incomplete, after: after?.incomplete)
        }
        return nil
    }

    private static func problem(
        _ id: String, _ reason: IncomparableProvider.Reason, environment: String? = nil, before: String?, after: String?
    ) -> IncomparableProvider {
        switch (before, after) {
        case let (before?, after?):
            .init(provider: id, environment: environment, reason: reason, side: .both, detail: "before: \(before), after: \(after)")
        case let (before?, nil):
            .init(provider: id, environment: environment, reason: reason, side: .before, detail: before)
        case let (nil, after?):
            .init(provider: id, environment: environment, reason: reason, side: .after, detail: after)
        case (nil, nil):
            preconditionFailure("A reported scan problem must affect at least one side")
        }
    }
}

// Providers and environments use the same failure precedence and diagnostics.
private protocol ScanOutcome {
    var status: ProviderScanStatus { get }
    var complete: Bool { get }
    var error: String? { get }
    var warning: String? { get }
}

extension ProviderScanRecord: ScanOutcome {}
extension EnvironmentScanRecord: ScanOutcome {}

private extension ScanOutcome {
    var failure: String? { status == .failed ? error ?? "Scan failed" : nil }
    var incomplete: String? { complete ? nil : warning ?? "Incomplete scan" }
}
