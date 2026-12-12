class SweepPkg < Formula
  desc "Multi-environment package diagnostics, guarded operations, link repair and manifests for AI agents"
  homepage "https://github.com/JadeSnow7/SweepPkg"
  version "0.3.0"
  license "Apache-2.0"

  on_macos do
    on_arm do
      url "https://github.com/JadeSnow7/SweepPkg/releases/download/v0.3.0/sweep-pkg_0.3.0_darwin_arm64.tar.gz"
      sha256 "20f1bf0c7cc0f11c0abbf6781cf538fe81c7f20ae17432d96e0d683b734a79ce"
    end
  end

  on_linux do
    on_intel do
      url "https://github.com/JadeSnow7/SweepPkg/releases/download/v0.3.0/sweep-pkg_0.3.0_linux_x86_64.tar.gz"
      sha256 "159c864be915028383a832f894638545e24cac4c0ae04831af8f959ff75597be"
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
    assert_match '"env_list"', shell_output("SWEEP_PKG_REGISTRY_PATH=#{testpath}/reg.json #{bin}/sweep-pkg env list --json")
  end
end
