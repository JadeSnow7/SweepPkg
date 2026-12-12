import Foundation

public enum OperationSafety: String, Encodable, Sendable {
    case safe, caution, blocked
}

public struct OperationStep: Encodable, Sendable {
    public let stepId: String
    public let action: String
    public let provider: String?
    public let environmentId: String?
    public let target: String
    public let executable: String?
    public let arguments: [String]?
    public let safety: OperationSafety
    public let reasons: [String]
    public let affectedDependents: [String]?
    public let affectedEnvironments: [String]?

    // Local filesystem precondition captured by a planner; never accept it from a JSON document.
    let parentIdentity: FileIdentity?
    private enum CodingKeys: String, CodingKey {
        case stepId, action, provider, environmentId, target, executable, arguments, safety, reasons, affectedDependents, affectedEnvironments
    }

    init(action: String, target: String, provider: String? = nil, environmentId: String? = nil,
         executable: String? = nil, arguments: [String]? = nil, safety: OperationSafety, reasons: [String],
         affectedDependents: [String]? = nil, affectedEnvironments: [String]? = nil, parentIdentity: FileIdentity? = nil) {
        self.parentIdentity = parentIdentity
        stepId = UUID().uuidString
        self.action = action
        self.target = target
        self.provider = provider
        self.environmentId = environmentId
        self.executable = executable
        self.arguments = arguments
        self.safety = safety
        self.reasons = reasons
        self.affectedDependents = affectedDependents
        self.affectedEnvironments = affectedEnvironments
    }
}

public struct OperationPlanSummary: Encodable, Sendable {
    public let totalSteps: Int
    public let safeSteps: Int
    public let cautionSteps: Int
    public let blockedSteps: Int
    public let estimatedReclaimBytes: Int64
}

public struct OperationPlanDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "operation_plan"
    public let generatedAt = SweepPkgJSON.timestamp()
    public let tool = ToolInfo()
    public let operationId = UUID().uuidString
    public let command: String
    public let dryRun = true
    public let summary: OperationPlanSummary
    public let steps: [OperationStep]
    public let warnings: [String]

    init(command: String, steps: [OperationStep], warnings: [String] = [], estimatedReclaimBytes: Int64 = 0) {
        self.command = command
        self.steps = steps
        self.warnings = warnings
        summary = OperationPlanSummary(totalSteps: steps.count, safeSteps: steps.filter { $0.safety == .safe }.count,
                                       cautionSteps: steps.filter { $0.safety == .caution }.count,
                                       blockedSteps: steps.filter { $0.safety == .blocked }.count,
                                       estimatedReclaimBytes: estimatedReclaimBytes)
    }
}

public struct OperationStepResult: Encodable, Sendable {
    public enum Status: String, Encodable, Sendable {
        case succeeded, failed, skipped, blocked
    }
    public let stepId: String
    public let status: Status
    public let exitCode: Int32?
    public let durationMs: Int
    public let stdoutSummary: String?
    public let stderrSummary: String?
}

public struct OperationAudit: Encodable, Sendable {
    public let auditDir: String
    public let beforeSnapshot: String
    public let afterSnapshot: String
    public let receiptFile: String
    public let diffSummary: DiffSummary
}

public struct OperationReceiptDocument: Encodable, Sendable {
    public enum Status: String, Encodable, Sendable {
        case succeeded, partial, failed, blocked
    }
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "operation_receipt"
    public let generatedAt = SweepPkgJSON.timestamp()
    public let tool = ToolInfo()
    public let operationId: String
    public let command: String
    public let dryRun = false
    public let summary: OperationPlanSummary
    public let steps: [OperationStep]
    public let warnings: [String]
    public let status: Status
    public let results: [OperationStepResult]
    public let audit: OperationAudit?

    init(plan: OperationPlanDocument, status: Status, results: [OperationStepResult], audit: OperationAudit? = nil,
         additionalWarnings: [String] = []) {
        operationId = plan.operationId
        command = plan.command
        summary = plan.summary
        steps = plan.steps
        warnings = plan.warnings + additionalWarnings
        self.status = status
        self.results = results
        self.audit = audit
    }
}
