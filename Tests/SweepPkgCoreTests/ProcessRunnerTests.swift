import Foundation
import SweepPkgCore
import Testing

@Suite(.serialized)
struct ProcessRunnerTests {
    let runner: any CommandRunning = ProcessRunner(config: .testing)

    @Test func capturesOutputEnvironmentAndExitCode() async {
        let result = await runner.run(
            executable: "/bin/sh", arguments: ["-c", "printf '%s' \"$CUSTOM\"; printf err >&2"],
            environment: ["CUSTOM": "hello"]
        )
        #expect(result.reason == .exit && result.exitCode == 0 && result.terminationStatus == 0)
        #expect(result.stdout == Data("hello".utf8) && result.stderr == Data("err".utf8))
        #expect(!result.stdoutTruncated && !result.stderrTruncated && !result.outputMayBeIncomplete)
    }

    @Test func nonzeroExit() async {
        let result = await runner.run(executable: "/bin/sh", arguments: ["-c", "exit 42"])
        #expect(result.reason == .exit && result.exitCode == 42 && result.terminationStatus == 42)
    }

    @Test func signalExit() async {
        let result = await runner.run(executable: "/bin/sh", arguments: ["-c", "kill -KILL $$"])
        #expect(result.reason == .signal(9) && result.exitCode == 9 && result.terminationStatus == 9)
    }

    @Test func startFailure() async {
        let result = await runner.run(executable: "/nonexistent/\(UUID().uuidString)", arguments: [])
        #expect(result.reason == .startFailed && result.exitCode == nil && result.terminationStatus == nil)
    }

    @Test func concurrentChildrenKeepBothStreamsSeparate() async {
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<40 {
                group.addTask {
                    let result = await runner.run(executable: "/bin/sh", arguments: [
                        "-c", #"printf 'out-%s' "$1"; printf 'err-%s' "$1" >&2"#, "sh", String(index),
                    ])
                    #expect(result.reason == .exit && result.exitCode == 0)
                    #expect(result.stdout == Data("out-\(index)".utf8))
                    #expect(result.stderr == Data("err-\(index)".utf8))
                    #expect(!result.stdoutTruncated && !result.stderrTruncated && !result.outputMayBeIncomplete)
                }
            }
        }
    }

    #if os(Linux)
    @Test func releasesBothCaptureDescriptors() async throws {
        let result = await runner.run(executable: "/bin/sh", arguments: [
            "-c", "readlink /proc/$$/fd/1; readlink /proc/$$/fd/2 >&2",
        ])
        let pipes = [result.stdout, result.stderr].map {
            String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines)
        }
        try #require(result.exitCode == 0 && pipes.allSatisfy { $0.hasPrefix("pipe:[") })
        // Identify these specific pipes: other suites can open or close unrelated fds concurrently.
        let directory = "/proc/self/fd"
        for fd in try FileManager.default.contentsOfDirectory(atPath: directory) {
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: directory + "/" + fd) {
                #expect(!pipes.contains(target))
            }
        }
    }
    #endif

    @Test func inheritedWriterDoesNotHideChildExit() async throws {
        let python = try #require(ToolLocator.find("python3"))
        let runner = ProcessRunner(config: .init(maxOutputSize: 32, timeout: 1))
        let result = await runner.run(executable: python.path, arguments: ["-c", """
            import subprocess, sys
            subprocess.Popen([sys.executable, "-c", "import time; time.sleep(4); print('late')"])
            print('parent')
            """])
        #expect(result.reason == .exit && result.exitCode == 0)
        #expect(result.stdout == Data("parent\n".utf8))
        #expect(result.outputMayBeIncomplete)
    }

    @Test func timeoutLetsTheProcessHandleTerm() async throws {
        let python = try #require(ToolLocator.find("python3"))
        let runner = ProcessRunner(config: .init(maxOutputSize: 32, timeout: 0.5))
        let script = """
            import signal, sys, time
            signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGTERM})
            def handle(_signum, _frame):
                sys.stdout.write("term")
                sys.stdout.flush()
                sys.exit(24)
            signal.signal(signal.SIGTERM, handle)
            time.sleep(10)
            """
        let result = await runner.run(executable: python.path, arguments: ["-u", "-c", script])
        #expect(result.reason == .timeout)
        #expect(result.exitCode == nil)
        #expect(result.terminationStatus == 24)
        #expect(result.stdout == Data("term".utf8))
    }

    @Test func timeoutEscalatesWhenTermIsIgnored() async {
        let runner = ProcessRunner(config: .init(maxOutputSize: 32, timeout: 1.0))
        let result = await runner.run(
            executable: "/bin/sh", arguments: ["-c", "trap '' TERM; printf ready; exec sleep 10"]
        )
        #expect(result.reason == .timeout)
        #expect(result.exitCode == nil)
        #expect(result.terminationStatus == 9)
        #expect(result.stdout == Data("ready".utf8))
        #expect(result.outputMayBeIncomplete)
    }

    @Test func drainsBothStreamsThroughTheirFinalBytes() async {
        let result = await runner.run(executable: "/bin/sh", arguments: [
            "-c", "set -e; dd if=/dev/zero bs=65536 count=2 >&2 2>/dev/null; printf err-tail >&2; " +
                "dd if=/dev/zero bs=65536 count=2 2>/dev/null; printf out-tail",
        ])
        let prefix = Data(repeating: 0, count: 2 * 65536)
        #expect(result.reason == .exit && result.exitCode == 0)
        #expect(result.stdout == prefix + Data("out-tail".utf8))
        #expect(result.stderr == prefix + Data("err-tail".utf8))
        #expect(!result.stdoutTruncated && !result.stderrTruncated && !result.outputMayBeIncomplete)
    }

    @Test func retainsExactLimitAndDrainsBothPipesPastLimit() async {
        let runner = ProcessRunner(config: .init(maxOutputSize: 4, timeout: 5))
        let exact = await runner.run(executable: "/bin/sh", arguments: ["-c", "printf 1234; printf abcd >&2"])
        #expect(exact.stdout == Data("1234".utf8) && exact.stderr == Data("abcd".utf8))
        #expect(!exact.stdoutTruncated && !exact.stderrTruncated)

        let result = await runner.run(
            executable: "/bin/sh", arguments: ["-c", "set -e; dd if=/dev/zero bs=65536 count=4 >&2 2>/dev/null; " +
                "dd if=/dev/zero bs=65536 count=4 2>/dev/null"]
        )
        #expect(result.reason == .exit && result.exitCode == 0)
        #expect(result.stdout == Data(repeating: 0, count: 4) && result.stdoutTruncated)
        #expect(result.stderr == Data(repeating: 0, count: 4) && result.stderrTruncated)
    }
}
