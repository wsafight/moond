class Moond < Formula
  desc "Lightweight native process manager (Daemon & Cluster Supervisor) for MoonBit"
  homepage "https://wsafight.github.io/moond/"
  license "MIT"
  version "0.2.2"

  on_macos do
    # MoonBit only ships an arm64 toolchain for macOS, so there is no
    # darwin-x86_64 release binary; Intel Mac users should build from source.
    if Hardware::CPU.arm?
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-darwin-arm64.tar.gz"
      sha256 "0ce30701f4666e2b88c13c793812d5d2944164b7095d9b5692af43859367084b"
    else
      odie "moond has no prebuilt binary for Intel Macs (MoonBit ships no x86_64 toolchain); please build from source"
    end
  end

  on_linux do
    if Hardware::CPU.arm?
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-linux-arm64.tar.gz"
      sha256 "07dc60497ec8434e8d20a7f900315f542c03a2eb3a18aac9a00ce77b176a6a03"
    else
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-linux-x86_64.tar.gz"
      sha256 "e2a5e5bdcd19523330632149ce7e9b1fa7d2e99f6709419dd33655d9242c48ed"
    end
  end

  def install
    bin.install Dir["moond-*"].first => "moond"
  end

  test do
    assert_match "moond", shell_output("#{bin}/moond version")
  end
end
