class SweepPkg < Formula
  desc "Read-only package inventory and analysis for developers and AI agents"
  homepage "https://github.com/JadeSnow7/SweepPkg"
  version "0.1.0"
  license "Apache-2.0"

  on_macos do
    on_arm do
      url "https://github.com/JadeSnow7/SweepPkg/releases/download/v0.1.0/sweep-pkg_0.1.0_darwin_arm64.tar.gz"
      sha256 "2c4df7ef2529db6765cbc4ca860350dd17092d410ad177bcb29e1eabec1bd30d"
    end
  end

  on_linux do
    on_intel do
      url "https://github.com/JadeSnow7/SweepPkg/releases/download/v0.1.0/sweep-pkg_0.1.0_linux_x86_64.tar.gz"
      sha256 "a75a22c2524843fce5032bb79d9aa3d7ee8fedf04fa76d9d1b4d56faa826547a"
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
