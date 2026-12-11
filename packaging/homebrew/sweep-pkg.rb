class SweepPkg < Formula
  desc "Read-only package inventory and analysis for developers and AI agents"
  homepage "https://github.com/JadeSnow7/SweepPkg"
  version "0.1.1"
  license "Apache-2.0"

  on_macos do
    on_arm do
      url "https://github.com/JadeSnow7/SweepPkg/releases/download/v0.1.1/sweep-pkg_0.1.1_darwin_arm64.tar.gz"
      sha256 "8187153ef64cbf18da49bd80d3e3f1fde89b3b2b19e6a7fee0ba4f027c544828"
    end
  end

  on_linux do
    on_intel do
      url "https://github.com/JadeSnow7/SweepPkg/releases/download/v0.1.1/sweep-pkg_0.1.1_linux_x86_64.tar.gz"
      sha256 "a854527609fb2987606d4043cfc44544955226c2e1e8272c2db478890181528e"
    end
  end

  def install
    bin.install "sweep-pkg"
    generate_completions_from_executable(bin/"sweep-pkg", "completion")
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/sweep-pkg --version")
    assert_match '"homebrew_formula"', shell_output("#{bin}/sweep-pkg providers --json")
  end
end
