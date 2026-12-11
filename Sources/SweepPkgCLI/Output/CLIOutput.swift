import Foundation
import SweepPkgCore

enum CLIOutput {
    static func json(_ document: some Encodable) throws {
        var data = try SweepPkgJSON.encode(document)
        data.append(0x0A)
        try FileHandle.standardOutput.write(contentsOf: data)
    }

    static func text(_ message: String) throws {
        try FileHandle.standardOutput.write(contentsOf: Data((message + "\n").utf8))
    }

    static func error(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    static func scanDiagnostics(_ results: [PackageScanResult], style: TerminalStyle) {
        for result in results {
            TextFormatter.diagnostics(ProviderScanRecord(result), style: style).forEach(error)
        }
    }

    static func packages(_ providers: [ProviderScanRecord], display: DisplayOptions) throws {
        try text(TextFormatter.packages(providers, style: display.stdout))
        let stderr = display.stderr
        for provider in providers {
            for message in TextFormatter.diagnostics(provider, style: stderr) {
                error(message)
            }
        }
    }
}
