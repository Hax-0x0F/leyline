#!/bin/sh
# Builds and tests the macOS shell: the core's library, libghostty-vt, the
# Swift package, its tests, and a release build without the Debug
# automation. scripts/check.sh runs it on macOS, and CI runs it on a macOS
# runner.
set -eu
cd "$(dirname "$0")/../../.."

platform/macos/scripts/build-core.sh
platform/macos/scripts/build-vt.sh
cd platform/macos
swift build
swift test
# A release build must not contain the Debug automation (DebugBridge).
swift build -c release
if grep -aq LeylineDebugChannel "$(swift build -c release --show-bin-path)/Leyline"; then
  echo "The release build contains the Debug automation" >&2
  exit 1
fi
