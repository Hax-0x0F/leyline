#!/bin/sh
# Builds and tests the macOS shell: the core's library, libghostty-vt, the
# Swift package, its tests, and a release build without the Debug
# automation. scripts/check.sh runs it on macOS, and CI runs it on a macOS
# runner.
set -eu
cd "$(dirname "$0")/../../.."

platform/macos/scripts/build-core.sh
# The git tests with macOS's git (ADR 0025, section 8). The macOS CI job runs
# only this script, so they run here as well as in scripts/check.sh. They
# fail, never skip, without git on PATH.
(cd core && cargo test --locked -p leyline-core \
  --test git_two_people --test git_renames --test git_interrupt &&
  cargo test --locked -p leyline-ffi --test git)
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
