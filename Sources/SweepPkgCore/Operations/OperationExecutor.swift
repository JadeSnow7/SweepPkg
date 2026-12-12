import Foundation

extension CommandRunning {
    func runStep(_ id: String, executable: String, arguments: [String], environment: [String: String]) async -> OperationStepResult {
        let start = DispatchTime.now().uptimeNanoseconds
        let output = await run(executable: executable, arguments: arguments, environment: environment)
        let success = output.reason == .exit && output.exitCode == 0
        func summary(_ data: Data, truncated: Bool) -> String? {
            guard !data.isEmpty || truncated else { return nil }
            let text = String(decoding: data.prefix(2048), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text + (data.count > 2048 || truncated ? "…" : "")
        }
        var detail = summary(output.stderr, truncated: output.stderrTruncated)
        if !success {
            detail = [detail, "Process \(output.reason), exit \(output.exitCode.map(String.init) ?? "unknown")"]
                .compactMap { $0 }.joined(separator: "\n")
        }
        return .init(stepId: id, status: success ? .succeeded : .failed, exitCode: output.exitCode,
                     durationMs: Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000),
                     stdoutSummary: summary(output.stdout, truncated: output.stdoutTruncated), stderrSummary: detail)
    }
}

public struct OperationExecutor: Sendable {
    private let runner: any CommandRunning
    private let environment: [String: String]
    private let auditor: OperationAuditor

    public init(runner: any CommandRunning = ProcessRunner(config: .operation),
                environment: [String: String] = ProcessInfo.processInfo.environment, auditor: OperationAuditor) {
        self.runner = runner
        self.environment = ToolLocator.packageFinderEnvironment(from: environment)
        self.auditor = auditor
    }

    public func apply(_ plan: OperationPlanDocument, force: Bool = false, audit: Bool = true) async throws -> OperationReceiptDocument {
        func executable(_ step: OperationStep) -> Bool {
            (step.safety != .blocked || force) && step.executable != nil && step.arguments != nil
        }
        let session = audit && plan.steps.contains(where: executable) ? try await auditor.begin(operationId: plan.operationId) : nil
        var results = [OperationStepResult]()
        for step in plan.steps {
            guard executable(step), let path = step.executable, let arguments = step.arguments else {
                results.append(.init(stepId: step.stepId, status: .blocked, exitCode: nil, durationMs: 0, stdoutSummary: nil,
                                     stderrSummary: step.reasons.joined(separator: " ")))
                continue
            }
            // npm launchers use env node. Match the interpreter used when scanning the selected npm environment.
            var env = environment
            if step.provider == "npm" {
                let bin = URL(fileURLWithPath: path).deletingLastPathComponent().path
                env["PATH"] = bin + ":" + (env["PATH"] ?? "")
            }
            results.append(await runner.runStep(step.stepId, executable: path, arguments: arguments, environment: env))
        }
        let status: OperationReceiptDocument.Status
        if results.allSatisfy({ $0.status == .succeeded }) { status = .succeeded }
        else if results.contains(where: { $0.status == .succeeded }) { status = .partial }
        else if results.contains(where: { $0.status == .failed }) { status = .failed }
        else { status = .blocked }
        guard let (run, before) = session else { return .init(plan: plan, status: status, results: results) }
        let receipt: OperationReceiptDocument
        do {
            let audit = try await auditor.finish(run: run, before: before)
            receipt = .init(plan: plan, status: status, results: results, audit: audit)
        } catch {
            receipt = .init(plan: plan, status: status == .succeeded ? .partial : status, results: results,
                            additionalWarnings: ["After snapshot failed in \(run.path): \(error.localizedDescription)"])
        }
        try auditor.save(receipt, in: run)
        return receipt
    }
}
