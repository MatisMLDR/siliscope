#!/bin/zsh
# Standalone checks (no XCTest), compiled with swiftc against the app's sources and run one by one.
# Usage: Tests/run.sh [Name…] [-- flags]   e.g. Tests/run.sh TemperatureChecks -- --require-sensors
# Without names, every Tests/*Checks.swift runs. Some read the real hardware: run them on an Apple silicon Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

names=()
while (( $# )) && [[ "$1" != "--" ]]; do names+=("$1"); shift; done
[[ "${1:-}" == "--" ]] && shift
(( ${#names} )) || names=(Tests/*Checks.swift(:t:r))

OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
SOURCES=(App/**/*.swift(.))
SOURCES=(${SOURCES:#App/SiliscopeApp.swift})
for name in $names; do
  print "→ $name"
  xcrun swiftc -Onone -parse-as-library -swift-version 6 -target arm64-apple-macos26.0 \
    "Tests/$name.swift" $SOURCES -o "$OUT/$name"
  "$OUT/$name" "$@"
done
print "→ all checks passed"
