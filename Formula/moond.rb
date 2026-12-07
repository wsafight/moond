class Moond < Formula
  desc "Lightweight native process manager (Daemon & Cluster Supervisor) for MoonBit"
  homepage "https://wsafight.github.io/moond/"
  license "MIT"
  version "0.2.1"

  on_macos do
    # MoonBit only ships an arm64 toolchain for macOS, so there is no
    # darwin-x86_64 release binary; Intel Mac users should build from source.
    if Hardware::CPU.arm?
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-darwin-arm64.tar.gz"
      sha256 "cdba6a658ae77dc3d8e9ce455f8f0620602326adbfd640ed7458c802eeafbde8"
    else
      odie "moond has no prebuilt binary for Intel Macs (MoonBit ships no x86_64 toolchain); please build from source"
    end
  end

  on_linux do
    if Hardware::CPU.arm?
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-linux-arm64.tar.gz"
      sha256 "d46ae6d557908be9167dad0255e28eca6b73ebfd62970ae73458565f3c7012dc"
    else
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-linux-x86_64.tar.gz"
      sha256 "bf46c023cf36a240ec5a3a14f18ec7027a6d7d96df6e4ae1396489face58405d"
    end
  end

  def install
    bin.install Dir["moond-*"].first => "moond"
  end

  test do
    assert_match "moond", shell_output("#{bin}/moond version")
  end
end
