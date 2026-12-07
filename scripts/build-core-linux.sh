#!/usr/bin/env bash
# Build YTPlaylistCore (pure Swift, no host) and run its tests.
# Works on Linux and macOS wherever the Swift toolchain is installed:
#   ./scripts/build-core-linux.sh
#
# The live network test is skipped by default (it needs two public
# playlist ids from the environment, so no id is hardcoded):
#   YTPLAYLIST_LIVE_ID_1=<id> YTPLAYLIST_LIVE_ID_2=<id> swift test --filter LiveVerificationTests
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v swift >/dev/null 2>&1; then
  echo "error: 'swift' not found. Install the Swift toolchain first:" >&2
  echo "  https://www.swift.org/install/" >&2
  exit 1
fi

swift --version
swift build
swift test
