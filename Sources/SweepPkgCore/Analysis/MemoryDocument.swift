import Foundation

public enum MemoryPressure: String, Encodable, Sendable {
    case normal, warning, critical

    static func classify(usedPercent: Double, swapFraction: Double = 0) -> Self {
        if usedPercent >= 90 || (usedPercent >= 75 && swapFraction >= 0.9) { return .critical }
        return usedPercent >= 75 ? .warning : .normal
    }
}

public struct MemorySummary: Encodable, Sendable {
    public let totalBytes: Int64
    public let usedBytes: Int64
    public let availableBytes: Int64
    public let usedPercent: Double
    public let pressure: MemoryPressure
    public let swapTotalBytes: Int64?
    public let swapUsedBytes: Int64?

    init(total: Int64, available: Int64, swapTotal: Int64?, swapUsed: Int64?, pressure: MemoryPressure? = nil,
         swapFraction: Double = 0) {
        totalBytes = total
        availableBytes = available
        usedBytes = total - available
        usedPercent = 100 * Double(usedBytes) / Double(total)
        self.pressure = pressure ?? .classify(usedPercent: usedPercent, swapFraction: swapFraction)
        swapTotalBytes = swapTotal
        swapUsedBytes = swapUsed
    }
}

public struct MemoryBreakdown: Encodable, Sendable {
    public let activeBytes: Int64?
    public let wiredBytes: Int64?
    public let compressedBytes: Int64?
    public let inactiveBytes: Int64?
    public let freeBytes: Int64?
    public let cachedBytes: Int64?
}

public struct MemoryProcess: Encodable, Sendable {
    public let pid: Int
    public let name: String
    public let rssBytes: Int64
    public let sharePercent: Double
}

public struct MemoryDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "memory"
    public let generatedAt: String
    public let tool = ToolInfo()
    public let platform: String
    public let summary: MemorySummary
    public let breakdown: MemoryBreakdown
    public let topProcesses: [MemoryProcess]
    public let warnings: [String]
}
