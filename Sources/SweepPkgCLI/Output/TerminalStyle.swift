import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct TerminalStyle {
    let enabled: Bool

    static func shouldUseColor(isTTY: Bool, noColorFlag: Bool, environment: [String: String]) -> Bool {
        isTTY && !noColorFlag && (environment["NO_COLOR"] ?? "").isEmpty && environment["TERM"] != "dumb"
    }

    static func stdout(noColor: Bool) -> Self { terminal(STDOUT_FILENO, noColor: noColor) }
    static func stderr(noColor: Bool) -> Self { terminal(STDERR_FILENO, noColor: noColor) }

    private static func terminal(_ fd: Int32, noColor: Bool) -> Self {
        Self(enabled: shouldUseColor(isTTY: isatty(fd) == 1, noColorFlag: noColor, environment: ProcessInfo.processInfo.environment))
    }

    private func styled(_ text: String, code: Int) -> String {
        enabled ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text
    }

    func bold(_ text: String) -> String { styled(text, code: 1) }
    func dim(_ text: String) -> String { styled(text, code: 2) }
    func green(_ text: String) -> String { styled(text, code: 32) }
    func red(_ text: String) -> String { styled(text, code: 31) }
    func yellow(_ text: String) -> String { styled(text, code: 33) }
    func magenta(_ text: String) -> String { styled(text, code: 35) }
    func cyan(_ text: String) -> String { styled(text, code: 36) }

    static func stripANSI(_ text: String) -> String {
        guard text.contains("\u{1B}[") else { return text }
        return text.replacingOccurrences(of: "\u{1B}\\[[0-?]*[ -/]*m", with: "", options: .regularExpression)
    }

    static func displayWidth(_ text: String) -> Int { stripANSI(text).count }
}
