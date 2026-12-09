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
# The RDP helper builds for real only against the FreeRDP prefix, which
# ordinary CI runs do not build (docs/rdp.md#building). With FREERDP_PREFIX
# set, lint it and run its unit tests here; without it, the workspace's
# steps in scripts/check.sh cover its stub.
if [ -n "${FREERDP_PREFIX:-}" ]; then
  (cd core && cargo clippy --locked -p leyline-rdp-helper --all-targets -- -D warnings &&
    cargo test --locked -p leyline-rdp-helper)
else
  echo "SKIPPED: the RDP helper's FreeRDP build and tests (no FREERDP_PREFIX)"
fi
# The GUI loops' launch guard (ADR 0027) and that every loop uses it. No
# GUI session or Debug app needed.
python3 -I platform/macos/scripts/test_launch_guard.py
cd platform/macos
swift build
swift test
# A release build must not contain the Debug automation (DebugBridge).
swift build -c release
if grep -aq LeylineDebugChannel "$(swift build -c release --show-bin-path)/Leyline"; then
  echo "The release build contains the Debug automation" >&2
  exit 1
fi
