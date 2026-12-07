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
      sha256 "8b93c0067a11dda994b276b059980b3e3b12194c4c26dc506a3abb870374bfbb"
    else
      odie "moond has no prebuilt binary for Intel Macs (MoonBit ships no x86_64 toolchain); please build from source"
    end
  end

  on_linux do
    if Hardware::CPU.arm?
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-linux-arm64.tar.gz"
      sha256 "0a5f5e981f540f0a9b79562c8dcba0ac343e68771eb6e44c174387e28c87843d"
    else
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-linux-x86_64.tar.gz"
      sha256 "ebbaa0e0bf6b360cdd4330f3585a2904c0db383512d894fd9e2c391385cc29a9"
    end
  end

  def install
    bin.install Dir["moond-*"].first => "moond"
  end

  test do
    assert_match "moond", shell_output("#{bin}/moond version")
  end
end
