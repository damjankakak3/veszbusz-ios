#!/usr/bin/env bash
# Builds and tests the core package; prints only errors, warnings and results.
# Usage: scripts/core-test.sh [build|test] [extra swift arguments]
set -uo pipefail
cd "$(dirname "$0")/../Packages/VeszBuszCore"
[ -d "$HOME/swift/usr/bin" ] && PATH="$HOME/swift/usr/bin:$PATH"
command -v swift > /dev/null || { echo "Swift 6.2 or newer is needed: https://swift.org/install" >&2; exit 1; }
mode="${1:-test}"; shift || true
[ "$mode" = build ] && cmd=(swift build --build-tests) || cmd=(swift test)
"${cmd[@]}" "$@" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' \
  | grep -E '^/[^ ]+:[0-9]+:[0-9]+: (error|warning)|^macro expansion.*error|note: expanded code|✘|Test run|Build complete|error: .*(link|undefined)|^error: [^S]' | sort -u | cut -c1-600
exit "${PIPESTATUS[0]}"
