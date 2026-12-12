import Foundation
import SweepPkgCore

enum TextFormatter {
    static func envList(_ document: EnvListDocument, style: TerminalStyle) -> String {
        guard !document.entries.isEmpty else { return "No matching registrations." }
        let columns = ["ID", "KIND", "LABEL", "PATH"] + (document.checked ? ["CHECK"] : [])
        return table([columns.map(style.bold)] + document.entries.map { row in
            let entry = row.entry
            return [entry.id, entry.kind.rawValue, entry.label, entry.path] + (document.checked ? [row.reason ?? "valid"] : [])
        })
    }

    static func envMutation(_ document: EnvMutationDocument) -> String {
        if document.action == "prune" && document.affectedEntries.isEmpty {
            return "No invalid entries found."
        }
        var lines = [document.dryRun ? "Would prune \(document.affectedEntries.count) invalid entries." : document.status.capitalized]
        lines += document.affectedEntries.map { row in
            let entry = row.entry
            return "\(entry.id)  \(entry.label)  \(entry.path)" + (row.reason.map { "  " + $0 } ?? "")
        }
        if document.dryRun {
            lines.append("Dry-run only — no changes were made. Re-run with --apply to execute this plan.")
        }
        return lines.joined(separator: "\n")
    }

    static func providers(_ providers: [ProviderAvailability], style: TerminalStyle = TerminalStyle(enabled: false)) -> String {
        table([["ID", "NAME", "AVAILABLE", "EXECUTABLE"].map(style.bold)] + providers.map {
            [$0.id, $0.displayName, $0.available ? style.green("yes") : style.dim("no"), $0.executablePath ?? "-"]
        })
    }

    static func packages(_ providers: [ProviderScanRecord], style: TerminalStyle = TerminalStyle(enabled: false)) -> String {
        table([["PROVIDER", "ENVIRONMENT", "NAME", "VERSION"].map(style.bold)] + providers.flatMap { provider in
            provider.packages.map { package in
                let label = provider.environments?.first { $0.id == package.environmentId }?.label
                return [provider.id, label ?? package.environmentId ?? "-", package.name, package.version]
            }
        })
    }

    static func listSummary(_ document: ListSummaryDocument, style: TerminalStyle) -> String {
        table([["PROVIDER", "STATUS", "COMPLETE", "ENVIRONMENTS", "PACKAGES"].map(style.bold)] + document.providers.map {
            [$0.id, $0.status.rawValue, String($0.complete), String($0.environments.count), String($0.packageCount)]
        }, rightAlignedColumns: [3, 4])
    }

    static func diagnostics(_ provider: ProviderScanRecord, style: TerminalStyle = TerminalStyle(enabled: false)) -> [String] {
        if provider.status != .notInstalled, let environments = provider.environments, !environments.isEmpty {
            return environments.compactMap { environment in
                let name = providerName(provider.id, environment: environment.id)
                if environment.status == .failed {
                    return "\(name): \(style.red("scan failed")): \(singleLine(environment.error ?? "Scan failed"))"
                }
                if environment.status == .ok, let warning = environment.warning {
                    return "\(name): \(style.yellow("warning")): \(singleLine(warning))"
                }
                return nil
            }
        }
        switch provider.status {
        case .notInstalled: return ["\(provider.id): \(style.dim("not installed"))"]
        case .failed:
            guard let error = provider.error else { preconditionFailure("Missing scan failure message") }
            return ["\(provider.id): \(style.red("scan failed")): \(singleLine(error))"]
        case .ok:
            guard let warning = provider.warning else { return [] }
            return ["\(provider.id): \(style.yellow("warning")): \(singleLine(warning))"]
        }
    }

    private static func providerName(_ provider: String, environment: String?) -> String {
        guard let environment else { return provider }
        return "\(provider) [\(environment)]"
    }

    private static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    static func diff(_ diff: DiffDocument, style: TerminalStyle = TerminalStyle(enabled: false)) -> String {
        var rows: [[String]] = []
        for kind in [PackageChange.Kind.added, .removed, .changed] {
            for change in diff.changes where change.kind == kind {
                let before = change.before.joined(separator: ", ")
                let after = change.after.joined(separator: ", ")
                let name = providerName(change.provider, environment: change.environment)
                switch kind {
                case .added: rows.append([style.green("+") + " " + name, change.name, after])
                case .removed: rows.append([style.red("-") + " " + name, change.name, before])
                case .changed: rows.append([style.yellow("~") + " " + name, change.name, "\(before) -> \(after)"])
                }
            }
        }
        for change in diff.dependencyChanges ?? [] {
            let name = providerName(change.provider, environment: change.environment)
            let deltas = change.added.map { "+" + $0 } + change.removed.map { "-" + $0 }
            rows.append([style.yellow("~") + " " + name, change.name, "deps: " + deltas.joined(separator: ", ")])
        }
        for problem in diff.incomparable {
            let name = providerName(problem.provider, environment: problem.environment)
            rows.append([style.magenta("?") + " " + name, "\(problem.reason.rawValue) (\(problem.side.rawValue))"])
        }
        return rows.isEmpty ? "no changes" : table(rows)
    }

    static func deps(_ document: DepsDocument, style: TerminalStyle = TerminalStyle(enabled: false)) -> String {
        func names(_ values: [String]) -> String {
            values.isEmpty ? "none" : values.joined(separator: ", ")
        }
        if let query = document.query, let matches = document.matches {
            if matches.isEmpty { return "No matching package found for '\(query)'." }
            return matches.map { match in
                let header = "\(providerName(match.provider, environment: match.environment))  \(match.name)  \(match.version)"
                let safety = match.isSafeToRemove ? style.green("Safe to remove: yes") : style.red("Safe to remove: no")
                return """
                \(style.bold(header))
                  Direct dependencies: \(names(match.directDependencies))
                  Transitive dependencies: \(names(match.transitiveDependencies))
                  Unresolved dependencies: \(names(match.unresolvedDependencies))
                  Direct dependents: \(names(match.directDependents))
                  Transitive dependents: \(names(match.transitiveDependents))
                  \(safety)
                """
            }.joined(separator: "\n\n")
        }
        let summary = document.summary
        let rows = (document.leaves ?? []).map {
            [$0.provider, $0.environmentLabel ?? $0.environment ?? "-", $0.name, $0.version, names($0.directDependencies)]
        }
        return "\(summary.leafCount) top-level packages, \(summary.totalPackages) packages, \(summary.totalEdges) dependency edges\n"
            + table([["PROVIDER", "ENVIRONMENT", "NAME", "VERSION", "DIRECT DEPENDENCIES"].map(style.bold)] + rows)
    }

    static func duplicates(_ document: DuplicatesDocument, style: TerminalStyle = TerminalStyle(enabled: false)) -> String {
        guard !document.groups.isEmpty else { return "No duplicate packages found." }
        let sections = document.groups.map { group in
            let rows = group.instances.map {
                [$0.provider, $0.environmentLabel ?? $0.environment ?? "-", $0.version, $0.installPath ?? "-",
                 bytes($0.ownBytes), bytes($0.exclusiveBytes), $0.inDegree.map(String.init) ?? "-", $0.pathHit?.rawValue ?? "-"]
            }
            var lines = ["\(group.normalizedName)  \(group.kind.rawValue)  \(group.reason.rawValue)",
                         table([["PROVIDER", "ENVIRONMENT", "VERSION", "INSTALL PATH", "OWN", "EXCLUSIVE", "DEPENDENTS", "PATH"].map(style.bold)] + rows)]
            if let advice = group.recommendation {
                lines.append("\(advice.action.rawValue) · estimated reclaim \(bytes(advice.reclaimableBytes))")
                lines += advice.reasons + advice.suggestedCommands
            }
            return lines.joined(separator: "\n")
        }
        return (sections + (document.warnings ?? []).map { "Warning: " + $0 }).joined(separator: "\n\n")
    }

    static func doctor(_ document: DoctorDocument, style: TerminalStyle = TerminalStyle(enabled: false)) -> String {
        let summary = document.summary
        if document.issues.isEmpty {
            return style.green("No broken paths found (checked \(summary.checkedPackages) packages, \(summary.checkedEnvironments) environments).")
        }
        return table([["ISSUE", "PROVIDER", "ENVIRONMENT", "NAME", "VERSION", "PATH"].map(style.bold)] + document.issues.map { issue in
            let kind = issue.issue == .missingExecutable ? style.red(issue.issue.rawValue) : style.yellow(issue.issue.rawValue)
            return [kind, issue.provider, issue.environment ?? "-", issue.name ?? "-", issue.version ?? "-", issue.path]
        })
    }

    static func size(_ document: SizeDocument, style: TerminalStyle = TerminalStyle(enabled: false)) -> String {
        if let query = document.query, document.packages.isEmpty { return "No matching package found for '\(query)'." }
        let providers = table([["PROVIDER", "PACKAGES", "SIZE"].map(style.bold)] + document.byProvider.map {
            [$0.provider, String($0.packageCount), bytes($0.totalBytes)]
        }, rightAlignedColumns: [1, 2])
        let packages = table([["PROVIDER", "ENVIRONMENT", "NAME", "VERSION", "OWN", "EXCLUSIVE", "SHARED", "CLOSURE"].map(style.bold)]
            + document.packages.map {
                [$0.provider, $0.environmentLabel ?? $0.environment ?? "-", $0.name, $0.version,
                 bytes($0.ownBytes), bytes($0.exclusiveBytes), bytes($0.sharedBytes), bytes($0.closureBytes)]
            }, rightAlignedColumns: [4, 5, 6, 7])
        let total = style.bold("Total (deduplicated): \(bytes(document.summary.totalBytes))")
        return "\(providers)\n\n\(packages)\n\n\(total)"
    }

    private static func bytes(_ count: Int64?) -> String {
        guard let count else { return "-" }
        guard count >= 1000 else { return "\(count) B" }
        var value = Double(count)
        for unit in ["KB", "MB", "GB", "TB", "PB", "EB"] {
            value /= 1000
            if value < 1000 { return String(format: "%.1f %@", value, unit) }
        }
        preconditionFailure("Int64 byte count exceeds exabyte range")
    }

    private static func table(_ rows: [[String]], rightAlignedColumns: Set<Int> = []) -> String {
        var widths = Array(repeating: 0, count: rows.map(\.count).max() ?? 0)
        for row in rows {
            // Ragged diff rows end with free-form text, which needs no padding.
            for (index, cell) in row.enumerated() where index < row.count - 1 || rightAlignedColumns.contains(index) {
                widths[index] = max(widths[index], TerminalStyle.displayWidth(cell))
            }
        }
        return rows.map { row in
            row.enumerated().map { index, cell in
                let rightAligned = rightAlignedColumns.contains(index)
                if index == row.count - 1 && !rightAligned { return cell }
                let padding = String(repeating: " ", count: widths[index] - TerminalStyle.displayWidth(cell))
                return rightAligned ? padding + cell : cell + padding
            }.joined(separator: "  ")
        }.joined(separator: "\n")
    }
}

extension TextFormatter {
    static func graph(_ document: GraphDocument, style: TerminalStyle) -> String {
        let summary = document.summary
        var lines = [style.bold(document.mode == "diff" ? "Dependency graph changes" : "Dependency graph"),
                     "\(summary.nodeCount) nodes, \(summary.edgeCount) edges, \(summary.clusterCount) clusters"]
        if let added = summary.addedCount, let removed = summary.removedCount, let updated = summary.updatedCount {
            lines.append("\(added) added, \(removed) removed, \(updated) updated")
        } else {
            lines.append("\(summary.orphanCount) orphans, \(summary.duplicateGroupCount) duplicate groups, \(summary.clusterLinkCount) runtime links")
        }
        if let total = summary.totalBytes { lines.append("Total (deduplicated): \(bytes(total))") }
        if !document.clusters.isEmpty {
            lines += ["", table([["CLUSTER", "NODES"].map(style.bold)] + document.clusters.map { [$0.displayName, String($0.nodeCount)] },
                                 rightAlignedColumns: [1])]
        }
        if document.mode == "live" {
            let hubs = document.nodes.filter { $0.inDegree > 0 }.sorted {
                $0.inDegree == $1.inDegree ? $0.id < $1.id : $0.inDegree > $1.inDegree
            }.prefix(5)
            if !hubs.isEmpty { lines.append("Most depended on: " + hubs.map { "\($0.name) (\($0.inDegree))" }.joined(separator: ", ")) }
            let orphans = document.nodes.filter(\.isOrphan).prefix(5)
            if !orphans.isEmpty { lines.append("Orphans: " + orphans.map(\.name).joined(separator: ", ")) }
        }
        return lines.joined(separator: "\n")
    }

    static func memory(_ document: MemoryDocument, style: TerminalStyle) -> String {
        let summary = document.summary
        let filled = Int(summary.usedPercent / 5)
        let bar = String(repeating: "█", count: filled) + String(repeating: "░", count: 20 - filled)
        let badge: String
        switch summary.pressure {
        case .normal: badge = style.green("normal")
        case .warning: badge = style.yellow("warning")
        case .critical: badge = style.red("critical")
        }
        var lines = [style.bold("Memory · " + document.platform),
                     "\(bar) \(String(format: "%.1f%%", summary.usedPercent))  \(bytes(summary.usedBytes)) / \(bytes(summary.totalBytes))",
                     "Available: \(bytes(summary.availableBytes))  Pressure: \(badge)",
                     "Swap: \(bytes(summary.swapUsedBytes)) used / \(bytes(summary.swapTotalBytes)) total"]
        let b = document.breakdown
        let values = [("Active", b.activeBytes), ("Wired", b.wiredBytes), ("Compressed", b.compressedBytes),
                      ("Inactive", b.inactiveBytes), ("Free", b.freeBytes), ("Cached", b.cachedBytes)]
        lines += ["", values.compactMap { label, value in value.map { "\(label): \(bytes($0))" } }.joined(separator: "  ")]
        if !document.topProcesses.isEmpty {
            lines += ["", table([["PID", "PROCESS", "RSS", "% RAM"].map(style.bold)] + document.topProcesses.map {
                [String($0.pid), $0.name, bytes($0.rssBytes), String(format: "%.1f", $0.sharePercent)]
            }, rightAlignedColumns: [0, 2, 3])]
        }
        return lines.joined(separator: "\n")
    }
}

extension TextFormatter {
    static func worktrees(_ document: WorktreesDocument, style: TerminalStyle) -> String {
        let summary = document.summary
        var lines = [style.bold("Git worktrees"),
                     "\(summary.repositoryCount) repositories · \(summary.worktreeCount) worktrees · \(bytes(summary.totalWorktreeBytes))",
                     "\(summary.safeCount) safe (\(bytes(summary.safeBytes))) · \(summary.cautionCount) caution · \(summary.protectedCount) protected"]
        for repo in document.repositories {
            lines.append("\n\(style.bold(repo.path)) · Git directory \(bytes(repo.gitDirBytes))")
            if repo.appleDoublePackFiles > 0 { lines.append("  AppleDouble pack files: \(repo.appleDoublePackFiles)") }
        }
        for tree in document.worktrees {
            let grade = switch tree.safety {
            case .safe: style.green("safe")
            case .caution: style.yellow("caution")
            case .protected: style.dim("protected")
            }
            lines.append("\n\(grade)  \(tree.path)  \(bytes(tree.sizeBytes))")
            lines.append("  " + tree.reasons.joined(separator: " · "))
            if let command = tree.suggestedCommand { lines.append("  " + command) }
        }
        return lines.joined(separator: "\n")
    }
}

extension TextFormatter {
    private static func grade(_ safety: SafetyGrade, style: TerminalStyle) -> String {
        switch safety {
        case .safe: style.green(safety.rawValue)
        case .caution: style.yellow(safety.rawValue)
        case .protected: style.dim(safety.rawValue)
        }
    }

    static func artifacts(_ document: ArtifactsDocument, style: TerminalStyle) -> String {
        let s = document.summary
        var lines = [style.bold("Build artifacts"),
                     "\(s.artifactCount) artifacts in \(s.projectCount) projects · \(bytes(s.totalBytes))",
                     "Safe: \(bytes(s.safeBytes)) · Caution: \(bytes(s.cautionBytes))"]
        for item in document.artifacts {
            lines += ["\n\(grade(item.safety, style: style))  \(item.path)  \(bytes(item.sizeBytes))",
                      "  " + item.reasons.joined(separator: " · "), "  " + item.suggestedCommand]
        }
        return lines.joined(separator: "\n")
    }

    static func caches(_ document: CachesDocument, style: TerminalStyle) -> String {
        let s = document.summary
        let rows = document.entries.map {
            [grade($0.safety, style: style), $0.category.rawValue, $0.exists ? bytes($0.sizeBytes) : "missing", $0.path]
        }
        return [style.bold("Package and AI caches"), "\(s.entryCount) entries · \(bytes(s.totalBytes))",
                "Safe: \(bytes(s.safeBytes)) · Caution: \(bytes(s.cautionBytes))",
                table([["SAFETY", "CATEGORY", "SIZE", "PATH"].map(style.bold)] + rows, rightAlignedColumns: [2])]
            .joined(separator: "\n")
    }

    static func disk(_ document: DiskTreeDocument, style: TerminalStyle) -> String {
        let s = document.summary
        var lines = [style.bold("Disk usage · " + document.targetPath),
                     "\(bytes(s.totalPhysicalBytes)) physical · \(bytes(s.totalLogicalBytes)) logical · \(s.fileCount) files",
                     "Safe: \(bytes(s.reclaimableBytes)) · Caution: \(bytes(s.cautionBytes))"]
        func append(_ node: DiskTreeNode, indent: String) {
            let label = node.isCollapsedOther == true ? style.dim(node.name) : node.name
            let detail = node.isCollapsedOther == true ? "" : "  \(node.category.rawValue)  \(grade(node.safety, style: style))"
            lines.append("\(indent)\(label)  \(bytes(node.physicalBytes))\(detail)")
            for child in node.children ?? [] { append(child, indent: indent + "  ") }
        }
        append(document.root, indent: "")
        return lines.joined(separator: "\n")
    }
}

extension TextFormatter {
    static func reclaim(_ document: ReclaimDocument, style: TerminalStyle) -> String {
        let s = document.summary
        var lines = [style.bold("Reclaimable space"), "\(s.itemCount) items · \(bytes(s.totalBytes))",
                     "Safe: \(bytes(s.safeBytes)) (\(s.safeCount)) · Caution: \(bytes(s.cautionBytes)) (\(s.cautionCount))"]
        if !document.bySource.isEmpty {
            let rows = document.bySource.map { [$0.source.rawValue, String($0.count), bytes($0.safeBytes), bytes($0.cautionBytes)] }
            lines += ["", table([["SOURCE", "ITEMS", "SAFE", "CAUTION"].map(style.bold)] + rows, rightAlignedColumns: [1, 2, 3])]
        }
        for item in document.items {
            lines.append("\n\(grade(item.safety, style: style))  \(item.title)  \(bytes(item.sizeBytes))")
            if let path = item.path { lines.append("  " + path) }
            lines.append("  " + item.reasons.joined(separator: " · "))
            if let command = item.suggestedCommand { lines.append("  " + command) }
        }
        return lines.joined(separator: "\n")
    }
}

extension TextFormatter {
    static func linkCheck(_ report: LinkCheckDocument) -> String {
        let summary = report.summary
        var lines = ["\(summary.shadowingCount) shadowed commands · \(summary.unlinkedFormulaCount) unlinked formulae · \(summary.brokenSymlinkCount) broken symlinks"]
        for issue in report.shadowing {
            lines.append("\(issue.command)  active: \(issue.active.path) (\(issue.active.ecosystem))")
            lines += issue.shadowed.map { "  shadowed: \($0.path) (\($0.ecosystem))" }
        }
        lines += report.unlinkedFormulae.map { "Unlinked formula: \($0.name)" }
        lines += report.brokenSymlinks.map { "Broken symlink (\($0.source)): \($0.path) → \($0.rawTarget)" }
        lines += report.warnings.map { "Warning: " + $0 }
        return lines.joined(separator: "\n")
    }

    static func operationPlan(_ plan: OperationPlanDocument) -> String {
        var lines = ["\(plan.command) · \(plan.steps.count) planned steps"]
        for step in plan.steps {
            let action: String
            if let executable = step.executable {
                action = ([executable] + (step.arguments ?? [])).joined(separator: " ")
            } else {
                action = "\(step.action) \(step.target)  " + (step.arguments ?? []).joined(separator: " → ")
            }
            lines.append("[\(step.safety.rawValue)] \(action)  \(step.reasons.joined(separator: ". "))")
            lines += affected(step)
        }
        if plan.summary.estimatedReclaimBytes > 0 { lines.append("Estimated reclaim: " + bytes(plan.summary.estimatedReclaimBytes)) }
        lines += plan.warnings.map { "Warning: " + $0 }
        if plan.steps.isEmpty { lines.append("Nothing needs changing.") }
        if plan.steps.isEmpty && !plan.command.hasPrefix("ops ") && plan.command != "manifest sync" { return lines.joined(separator: "\n") }
        if plan.summary.blockedSteps > 0 {
            lines.append("Dry-run only — no changes were made. Re-run with --apply to execute safe/caution steps, or add --force to override blocked steps.")
        } else {
            lines.append("Dry-run only — no changes were made. Re-run with --apply to execute this plan.")
        }
        return lines.joined(separator: "\n")
    }

    static func operationReceipt(_ receipt: OperationReceiptDocument) -> String {
        var lines = ["\(receipt.command) · \(receipt.status.rawValue)"]
        for (step, result) in zip(receipt.steps, receipt.results) {
            lines.append("[\(result.status.rawValue)] \(step.action) \(step.target)")
            if receipt.command.hasPrefix("ops "), result.status != .blocked { lines += step.reasons }
            lines += affected(step)
            if let stdout = result.stdoutSummary { lines.append("  " + stdout) }
            if let stderr = result.stderrSummary { lines.append("  " + stderr) }
        }
        if let audit = receipt.audit {
            let diff = audit.diffSummary
            lines.append("Audit: \(audit.auditDir) · \(diff.added) added, \(diff.removed) removed, \(diff.changed) changed, \(diff.incomparable) incomparable")
        }
        lines += receipt.warnings.map { "Warning: " + $0 }
        return lines.joined(separator: "\n")
    }
    private static func affected(_ step: OperationStep) -> [String] {
        (step.affectedDependents ?? []).map { "  Dependent: " + $0 }
            + (step.affectedEnvironments ?? []).map { "  Environment: " + $0 }
    }
}

extension TextFormatter {
    static func manifestExport(_ report: ManifestExportedDocument) -> String {
        (["Saved \(report.packageCount) packages and \(report.environmentCount) environments to \(report.file) (\(report.selectionMode.rawValue))."]
            + report.warnings.map { "Warning: " + $0 }).joined(separator: "\n")
    }

    static func manifestCheck(_ report: ManifestCheckDocument) -> String {
        let summary = report.summary
        var lines = ["\(report.manifestFile) · \(summary.satisfied) satisfied, \(summary.missing) missing, \(summary.versionMismatch) version mismatch, \(summary.missingEnvironments) missing environments"]
        for env in report.environments where env.status == .missing {
            lines.append("[missing environment] \(env.path) · \(env.reason ?? env.label)")
        }
        for item in report.items where item.status != .satisfied {
            var line = "[\(item.status.rawValue)] \(item.provider) \(item.name) \(item.version)"
            if let path = item.environmentPath { line += " in " + path }
            if !item.installedVersions.isEmpty { line += " (installed: " + item.installedVersions.joined(separator: ", ") + ")" }
            lines.append(line)
        }
        return (lines + report.warnings.map { "Warning: " + $0 }).joined(separator: "\n")
    }
}
