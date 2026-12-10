import ArgumentParser
import SweepPkgCore

@main
struct SweepPkgCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sweep-pkg",
        abstract: "Inspect installed packages and compare package snapshots.",
        version: SweepPkgVersion.current
    )
}
