import Foundation
#if os(macOS)
// Darwin exposes its process-initialized kernel page size as a mutable C global.
@preconcurrency import Darwin
#endif

enum MemoryReadError: LocalizedError {
    case invalidMeminfo(String)
    case hostStatistics(Int32)

    var errorDescription: String? {
        switch self {
        case .invalidMeminfo(let field): "Missing or invalid /proc/meminfo field: \(field)"
        case .hostStatistics(let status): "host_statistics64 failed with status \(status)"
        }
    }
}

enum LinuxMeminfoParser {
    static func parse(_ text: String) throws -> (MemorySummary, MemoryBreakdown) {
        var values = [String: Int64]()
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, fields[0].last == ":", fields[2] == "kB" else { continue }
            let key = String(fields[0].dropLast())
            guard let kib = Int64(fields[1]), kib >= 0, kib <= Int64.max / 1024 else {
                throw MemoryReadError.invalidMeminfo(key)
            }
            values[key] = kib * 1024
        }

        func required(_ key: String) throws -> Int64 {
            guard let bytes = values[key] else { throw MemoryReadError.invalidMeminfo(key) }
            return bytes
        }
        let total = try required("MemTotal")
        guard total > 0 else { throw MemoryReadError.invalidMeminfo("MemTotal") }
        let available: Int64
        if let measured = values["MemAvailable"] {
            available = min(measured, total)
        } else {
            // Cap each contribution at the remaining RAM, also bounding the sum.
            let free = min(try required("MemFree"), total)
            let buffers = min(try required("Buffers"), total - free)
            available = free + buffers + min(try required("Cached"), total - free - buffers)
        }
        let swap = try required("SwapTotal")
        let swapUsed = max(0, swap - (try required("SwapFree")))
        let summary = MemorySummary(total: total, available: available, swapTotal: swap, swapUsed: swapUsed,
                                    swapFraction: swap > 0 ? Double(swapUsed) / Double(swap) : 0)
        let breakdown = MemoryBreakdown(activeBytes: values["Active"], wiredBytes: nil, compressedBytes: nil,
                                        inactiveBytes: values["Inactive"], freeBytes: values["MemFree"], cachedBytes: values["Cached"])
        return (summary, breakdown)
    }
}

public struct MemoryMonitor: Sendable {
    private let runner: any CommandRunning

    public init(runner: any CommandRunning = ProcessRunner()) {
        self.runner = runner
    }

    public func snapshot(top: Int = 10) async throws -> MemoryDocument {
        precondition(top >= 0)
        var warnings = [String]()
        #if os(macOS)
        let platform = "macos"
        let (summary, breakdown) = try Self.macMemory(warnings: &warnings)
        #elseif os(Linux)
        let platform = "linux"
        let (summary, breakdown) = try LinuxMeminfoParser.parse(String(contentsOfFile: "/proc/meminfo", encoding: .utf8))
        #endif
        var processes = [MemoryProcess]()
        if top > 0 {
            let result = await runner.run(executable: "/bin/ps", arguments: ["-axo", "pid=,rss=,comm="], environment: ["LC_ALL": "C"])
            if result.reason == .exit && result.exitCode == 0 && !result.stdoutTruncated && !result.outputMayBeIncomplete {
                processes = Self.parseProcesses(String(decoding: result.stdout, as: UTF8.self), total: summary.totalBytes, top: top)
            } else {
                let reason = result.exitCode.map { "exit \($0)" } ?? String(describing: result.reason)
                warnings.append("Could not read complete process list from ps (\(reason)).")
            }
        }
        return MemoryDocument(generatedAt: SweepPkgJSON.timestamp(), platform: platform, summary: summary,
                              breakdown: breakdown, topProcesses: processes, warnings: warnings)
    }

    static func parseProcesses(_ text: String, total: Int64, top: Int) -> [MemoryProcess] {
        let processes: [MemoryProcess] = text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(maxSplits: 2, whereSeparator: \.isWhitespace)
            guard fields.count == 3, let pid = Int(fields[0]), pid >= 0,
                  let kib = Int64(fields[1]), kib >= 0, kib <= Int64.max / 1024 else { return nil }
            let name = (fields[2].trimmingCharacters(in: .whitespaces) as NSString).lastPathComponent
            let rss = kib * 1024
            return MemoryProcess(pid: pid, name: name, rssBytes: rss, sharePercent: 100 * Double(rss) / Double(total))
        }
        return Array(processes.sorted {
            $0.rssBytes == $1.rssBytes ? $0.pid < $1.pid : $0.rssBytes > $1.rssBytes
        }.prefix(top))
    }

    #if os(macOS)
    private static func macMemory(warnings: inout [String]) throws -> (MemorySummary, MemoryBreakdown) {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64()
        let capacity = MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let status = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { throw MemoryReadError.hostStatistics(status) }

        let page = Int64(vm_kernel_page_size)
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        let wired = Int64(stats.wire_count) * page
        let compressed = Int64(stats.compressor_page_count) * page
        let app = max(0, Int64(stats.internal_page_count) - Int64(stats.purgeable_count)) * page
        let available = total - min(total, app + wired + compressed)
        let breakdown = MemoryBreakdown(activeBytes: Int64(stats.active_count) * page, wiredBytes: wired,
                                        compressedBytes: compressed, inactiveBytes: Int64(stats.inactive_count) * page,
                                        freeBytes: Int64(stats.free_count) * page, cachedBytes: Int64(stats.external_page_count) * page)
        var swap = xsw_usage()
        var length = MemoryLayout.size(ofValue: swap)
        let hasSwap = sysctlbyname("vm.swapusage", &swap, &length, nil, 0) == 0
        if !hasSwap { warnings.append("Could not read vm.swapusage.") }
        var level: Int32 = 0
        length = MemoryLayout.size(ofValue: level)
        let pressure: MemoryPressure?
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &length, nil, 0) == 0 {
            pressure = [1: MemoryPressure.normal, 2: .warning, 4: .critical][level]
        } else {
            pressure = nil
        }
        let summary = MemorySummary(total: total, available: available, swapTotal: hasSwap ? Int64(swap.xsu_total) : nil,
                                    swapUsed: hasSwap ? Int64(swap.xsu_used) : nil, pressure: pressure)
        return (summary, breakdown)
    }
    #endif
}
