#!/usr/bin/env bash
# Install the formula the publish workflow would write, from a local tarball in
# a throwaway tap, and check the launchd job `brew services` would load. Needs
# macOS and Homebrew; it installs into, then removes from, this Mac's Homebrew.
set -euo pipefail

tap="netspeedy/drydock-check"
formula="${tap}/drydock"
export HOMEBREW_NO_AUTO_UPDATE=1
version="0.0.0"
# The throwaway formula shares drydock's name, so installing and removing it
# would collide with a real install. Checked before the cleanup trap is set.
if brew list --formula drydock >/dev/null 2>&1; then
  echo "check-formula: drydock is installed on this Mac; run this where it isn't (CI does)" >&2
  exit 1
fi
work="$(mktemp -d)"

cleanup() {
  brew uninstall --formula "${formula}" >/dev/null 2>&1 || true
  brew untrust --tap "${tap}" >/dev/null 2>&1 || true
  brew untap "${tap}" >/dev/null 2>&1 || true
  rm -rf "${work}"
}
trap cleanup EXIT

fail() {
  echo "check-formula: $*" >&2
  exit 1
}

# Include uncommitted changes to tracked files when run locally.
ref="$(git stash create)"
tarball="$(bash scripts/release/build-tarball.sh "${version}" "${ref:-HEAD}" "${work}")"
sha="$(shasum -a 256 "${tarball}" | awk '{ print $1 }')"

brew tap-new --no-git "${tap}" >/dev/null
# Recent Homebrew refuses to load formulae from taps nobody has trusted.
if brew trust --help >/dev/null 2>&1; then
  brew trust --tap "${tap}" >/dev/null
fi
bash scripts/release/render-formula.sh "file://${tarball}" "${sha}" > "$(brew --repository "${tap}")/Formula/drydock.rb"

brew install --formula "${formula}"
brew test "${formula}"

prefix="$(brew --prefix)"
installed="${prefix}/opt/drydock/bin/drydock"
[ "$(env -i HOME="${work}" PATH=/usr/bin:/bin "${installed}" --version)" = "drydock ${version}" ] ||
  fail "the installed script doesn't report version ${version}"

plist="${work}/drydock.plist"
brew ruby -e "puts Formula['${formula}'].service.to_plist" > "${plist}"
plutil -lint "${plist}" >/dev/null

value() { plutil -extract "$1" "$2" -o - "${plist}" 2>/dev/null; }
[ "$(value StartCalendarInterval json)" = '{"Minute":0}' ] ||
  fail "StartCalendarInterval is $(value StartCalendarInterval json), wanted {\"Minute\":0}"
[ "$(value RunAtLoad raw)" = "true" ] || fail "RunAtLoad isn't true"
[ "$(value ProgramArguments.0 raw)" = "${installed}" ] ||
  fail "ProgramArguments[0] is $(value ProgramArguments.0 raw), wanted ${installed}"
# StartInterval skips firings while the Mac sleeps; the calendar interval doesn't.
[ -z "$(value StartInterval raw)" ] || fail "StartInterval is set"
[ -z "$(value KeepAlive raw)" ] || fail "KeepAlive is set"
# The script rotates the file named here, and manual runs append to the path
# written into the installed script, so both must be the file launchd writes.
[ "$(value EnvironmentVariables.DRYDOCK_LOG raw)" = "$(value StandardOutPath raw)" ] ||
  fail "DRYDOCK_LOG ($(value EnvironmentVariables.DRYDOCK_LOG raw)) isn't launchd's log ($(value StandardOutPath raw))"
grep -qx "LOG_FILE_DEFAULT=\"$(value StandardOutPath raw)\"" "${installed}" ||
  fail "the installed script's LOG_FILE_DEFAULT isn't launchd's log"

echo "formula installs, tests and loads as an hourly calendar job"
