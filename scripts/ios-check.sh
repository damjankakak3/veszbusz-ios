#!/usr/bin/env bash
# Compiles the app and the widgets for the iOS simulator without a Mac, with the
# Swift SDK that xtool installs. Prints errors and warnings only.
# Usage: scripts/ios-check.sh [extra swift build arguments]
set -uo pipefail
cd "$(dirname "$0")/.."
[ -d "$HOME/swift/usr/bin" ] && PATH="$HOME/swift/usr/bin:$PATH"
command -v swift > /dev/null || { echo "Swift 6.2 or newer is needed: https://swift.org/install" >&2; exit 1; }
# Without this SwiftPM can miss a file added since the last run.
touch Package.swift Packages/*/Package.swift
swift build --build-system native --swift-sdk arm64-apple-ios-simulator --scratch-path build/ios "$@" 2>&1 \
  | sed 's/\x1b\[[0-9;]*m//g' \
  | grep -E '^/[^ ]+:[0-9]+:[0-9]+: (error|warning)|Build complete|error: .*(link|undefined|product|target)|macro expansion.*error' \
  | sed "s|$PWD/||" | sort -u | cut -c1-400
exit "${PIPESTATUS[0]}"
