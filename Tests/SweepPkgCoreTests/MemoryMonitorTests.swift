import Foundation
@testable import SweepPkgCore
import Testing

private actor ProcessListRunner: CommandRunning {
    let fails: Bool
    private(set) var calls = 0
    init(fails: Bool = false) { self.fails = fails }
    func run(executable: String, arguments: [String], environment: [String: String]) async -> CommandResult {
        calls += 1
        #expect(executable == "/bin/ps")
        #expect(arguments == ["-axo", "pid=,rss=,comm="])
        return CommandResult(exitCode: fails ? 1 : 0, terminationStatus: nil,
                             stdout: Data("  3   128   /tmp/Big App\n  1   128   /usr/bin/main\n 2  16 small\nbad\n".utf8),
                             stderr: Data(), stdoutTruncated: false, stderrTruncated: false, outputMayBeIncomplete: false, reason: .exit)
    }
}

struct MemoryMonitorTests {
    private let meminfo = """
        MemTotal: 1000 kB
        MemFree: 10 kB
        Buffers: 40 kB
        Cached: 150 kB
        Active: 300 kB
        Inactive: 100 kB
        SwapTotal: 100 kB
        SwapFree: 25 kB
        """

    @Test func linuxAvailabilityAndFallback() throws {
        let (fallback, b) = try LinuxMeminfoParser.parse(meminfo)
        #expect(fallback.availableBytes == 200 * 1024 && fallback.usedBytes == 800 * 1024)
        #expect(fallback.swapUsedBytes == 75 * 1024 && fallback.pressure == .warning)
        #expect(b.activeBytes == 300 * 1024 && b.cachedBytes == 150 * 1024 && b.wiredBytes == nil)
        let (direct, _) = try LinuxMeminfoParser.parse(meminfo + "\nMemAvailable: 375 kB")
        #expect(direct.availableBytes == 375 * 1024 && direct.pressure == .normal)
        #expect(throws: MemoryReadError.self) { try LinuxMeminfoParser.parse("MemTotal: 0 kB") }
    }

    @Test func pressureBoundaries() {
        #expect(MemoryPressure.classify(usedPercent: 74.99) == .normal)
        #expect(MemoryPressure.classify(usedPercent: 75) == .warning)
        #expect(MemoryPressure.classify(usedPercent: 89.99) == .warning)
        #expect(MemoryPressure.classify(usedPercent: 90) == .critical)
        #expect(MemoryPressure.classify(usedPercent: 80, swapFraction: 0.95) == .critical)
    }

    @Test func liveMemoryAndProcessOrdering() async throws {
        let runner = ProcessListRunner()
        let doc = try await MemoryMonitor(runner: runner).snapshot(top: 2)
        #expect(doc.topProcesses.map(\.pid) == [1, 3])
        #expect(doc.topProcesses.map(\.name) == ["main", "Big App"])
        #expect(doc.topProcesses[0].rssBytes == 128 * 1024)
        #expect(doc.topProcesses[0].sharePercent == 100 * Double(128 * 1024) / Double(doc.summary.totalBytes))
        #expect(doc.summary.totalBytes > 0 && doc.summary.usedBytes > 0)
        #expect(doc.summary.usedBytes + doc.summary.availableBytes == doc.summary.totalBytes)
        #expect((0...100).contains(doc.summary.usedPercent))
        #if os(macOS)
        #expect(doc.platform == "macos" && doc.summary.totalBytes == Int64(ProcessInfo.processInfo.physicalMemory))
        #expect(doc.breakdown.compressedBytes != nil && doc.breakdown.wiredBytes != nil)
        #else
        #expect(doc.platform == "linux" && doc.breakdown.freeBytes != nil)
        #endif
        #expect(await runner.calls == 1)
    }

    @Test func processFailureAndOptOut() async throws {
        let runner = ProcessListRunner(fails: true)
        let monitor = MemoryMonitor(runner: runner)
        #expect(try await monitor.snapshot(top: 0).topProcesses.isEmpty)
        #expect(await runner.calls == 0)
        let doc = try await monitor.snapshot(top: 1)
        #expect(doc.topProcesses.isEmpty && doc.warnings.contains { $0.contains("ps") })
        #expect(await runner.calls == 1)
    }
}
