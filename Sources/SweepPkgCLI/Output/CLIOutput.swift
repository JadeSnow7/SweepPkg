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

    static func scanDiagnostics(_ results: [PackageScanResult]) {
        for result in results {
            TextFormatter.diagnostics(ProviderScanRecord(result)).forEach(error)
        }
    }

    static func packages(_ providers: [ProviderScanRecord]) throws {
        try text(TextFormatter.packages(providers))
        for provider in providers {
            for message in TextFormatter.diagnostics(provider) {
                error(message)
            }
        }
    }
}
