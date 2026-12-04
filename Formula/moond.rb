class Moond < Formula
  desc "Lightweight native process manager (Daemon & Cluster Supervisor) for MoonBit"
  homepage "https://wsafight.github.io/moond/"
  license "MIT"
  version "0.2.0"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-darwin-arm64.tar.gz"
    else
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-darwin-x86_64.tar.gz"
    end
  end

  on_linux do
    if Hardware::CPU.arm?
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-linux-arm64.tar.gz"
    else
      url "https://github.com/wsafight/moond/releases/download/v#{version}/moond-linux-x86_64.tar.gz"
    end
  end

  def install
    bin.install Dir["moond-*"].first => "moond"
  end

  test do
    assert_match "moond", shell_output("#{bin}/moond version")
  end
end
