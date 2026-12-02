#!/usr/bin/env bash
# Print the Homebrew formula for a release. The publish workflow writes this to
# netspeedy/homebrew-tap, and check-formula.sh installs it, so CI tests what gets published.
#
# Usage: bash scripts/release/render-formula.sh <url> <sha256>
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <url> <sha256>" >&2
  exit 2
fi
url="$1"
sha256="$2"

if [[ ! "${sha256}" =~ ^[0-9a-f]{64}$ ]]; then
  echo "not a sha256: ${sha256}" >&2
  exit 1
fi

cat <<EOF
class Drydock < Formula
  desc "Prunes unused Docker images, build cache and volumes on a schedule"
  homepage "https://github.com/netspeedy/drydock"
  url "${url}"
  sha256 "${sha256}"
  license "MIT"

  depends_on :macos

  def install
    inreplace "drydock", /^LOG_FILE_DEFAULT=""$/, "LOG_FILE_DEFAULT=\"#{var}/log/drydock.log\""
    bin.install "drydock"
  end

  def caveats
    <<~EOS
      Start the hourly check, which also runs at login and after sleep:
        brew services start drydock

      A prune removes every stopped container, unused network, image no
      container uses, unused volume (named ones too) and all build cache.
      Settings go in ~/.config/drydock/config, which the first run
      creates with every setting commented out at its default.
      Check on it with: drydock status
    EOS
  end

  service do
    run [opt_bin/"drydock"]
    run_type :cron
    cron "0 * * * *"
    run_at_load true
    process_type :background
    environment_variables DRYDOCK_LOG: var/"log/drydock.log"
    log_path var/"log/drydock.log"
    error_log_path var/"log/drydock.log"
  end

  test do
    assert_match "drydock #{version}", shell_output("#{bin}/drydock --version")
  end
end
EOF
