class Moond < Formula
  desc "Lightweight native process manager (Daemon & Cluster Supervisor) for MoonBit"
  homepage "https://wsafight.github.io/moond/"
  license "MIT"
  version "0.2.0"

  on_macos do
    # MoonBit only ships an arm64 toolchain for macOS, so there is no
    # darwin-x86_64 release binary; Intel Mac users should build from source.
    if Hardware::CPU.arm?
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-darwin-arm64.tar.gz"
      sha256 "0000000000000000000000000000000000000000000000000000000000000000"
    else
      odie "moond has no prebuilt binary for Intel Macs (MoonBit ships no x86_64 toolchain); please build from source"
    end
  end

  on_linux do
    if Hardware::CPU.arm?
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-linux-arm64.tar.gz"
      sha256 "0000000000000000000000000000000000000000000000000000000000000000"
    else
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-linux-x86_64.tar.gz"
      sha256 "0000000000000000000000000000000000000000000000000000000000000000"
    end
  end

  def install
    bin.install Dir["moond-*"].first => "moond"
  end

  test do
    assert_match "moond", shell_output("#{bin}/moond version")
  end
end
