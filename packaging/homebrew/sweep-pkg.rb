class SweepPkg < Formula
  desc "Read-only package inventory and analysis for developers and AI agents"
  homepage "https://github.com/JadeSnow7/SweepPkg"
  version "0.1.0"
  license "Apache-2.0"

  # Replace both placeholder hashes with the values from SHA256SUMS.txt before publishing to the tap.
  on_macos do
    on_arm do
      url "https://github.com/JadeSnow7/SweepPkg/releases/download/v0.1.0/sweep-pkg_0.1.0_darwin_arm64.tar.gz"
      sha256 "0000000000000000000000000000000000000000000000000000000000000000"
    end
  end

  on_linux do
    on_intel do
      url "https://github.com/JadeSnow7/SweepPkg/releases/download/v0.1.0/sweep-pkg_0.1.0_linux_x86_64.tar.gz"
      sha256 "0000000000000000000000000000000000000000000000000000000000000000"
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
