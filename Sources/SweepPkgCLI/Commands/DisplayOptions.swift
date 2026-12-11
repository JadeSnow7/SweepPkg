import ArgumentParser

struct DisplayOptions: ParsableArguments {
    @Flag(help: "Output JSON.") var json = false
    @Flag(name: .customLong("no-color"), help: "Disable colored terminal output.") var noColor = false

    var stdout: TerminalStyle { .stdout(noColor: noColor || json) }
    var stderr: TerminalStyle { .stderr(noColor: noColor || json) }
}
