class SweepPkg < Formula
  desc "Read-only package, memory, worktree and developer disk diagnostics for AI agents"
  homepage "https://github.com/JadeSnow7/SweepPkg"
  version "0.2.0"
  license "Apache-2.0"

  on_macos do
    on_arm do
      url "https://github.com/JadeSnow7/SweepPkg/releases/download/v0.2.0/sweep-pkg_0.2.0_darwin_arm64.tar.gz"
      sha256 "1acda56493fbc4792e532f1c90fcba4b69f31ca1bb20f0e052a9658ceb0fa037"
    end
  end

  on_linux do
    on_intel do
      url "https://github.com/JadeSnow7/SweepPkg/releases/download/v0.2.0/sweep-pkg_0.2.0_linux_x86_64.tar.gz"
      sha256 "7478e7d070dcc52297bf8627d55a1145e244ba431011c94410775de652915773"
    end
  end

  def install
    bin.install "sweep-pkg"
    generate_completions_from_executable(bin/"sweep-pkg", "completion")
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/sweep-pkg --version")
    assert_match '"homebrew_formula"', shell_output("#{bin}/sweep-pkg providers --json")
    assert_match '"memory"', shell_output("#{bin}/sweep-pkg memory --top 0 --json")
  end
end
