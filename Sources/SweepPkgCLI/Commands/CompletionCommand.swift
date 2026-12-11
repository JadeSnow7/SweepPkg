import ArgumentParser
import Foundation

struct CompletionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "completion",
        abstract: "Generate a shell completion script for zsh, bash, or fish.",
        discussion: """
            For zsh, create the script and add its directory to fpath before compinit in ~/.zshrc.

              mkdir -p ~/.zfunc
              sweep-pkg completion zsh > ~/.zfunc/_sweep-pkg
              fpath=(~/.zfunc $fpath)
              autoload -Uz compinit && compinit

            For bash, add this line to ~/.bashrc.

              source <(sweep-pkg completion bash)

            For fish, install the script in the user completions directory.

              mkdir -p "$__fish_config_dir/completions"
              sweep-pkg completion fish > "$__fish_config_dir/completions/sweep-pkg.fish"
            """
    )

    enum Shell: String, ExpressibleByArgument, CaseIterable {
        case zsh, bash, fish
    }

    @Argument(help: "Target shell (zsh, bash, or fish).") var shell: Shell

    func run() throws {
        let target: CompletionShell = switch shell {
        case .zsh: .zsh
        case .bash: .bash
        case .fish: .fish
        }
        try FileHandle.standardOutput.write(contentsOf: Data(SweepPkgCLI.completionScript(for: target).utf8))
    }
}
