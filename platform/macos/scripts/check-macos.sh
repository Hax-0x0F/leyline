#!/bin/sh
# Builds and tests the macOS shell: the core's library, libghostty-vt, the
# Swift package, its tests, and a release build without the Debug
# automation. scripts/check.sh runs it on macOS, and CI runs it on a macOS
# runner.
set -eu
cd "$(dirname "$0")/../../.."

# The bundle's version is VERSION: scripts/release-bump.sh writes both keys
# into run.sh's Info.plist, and CFBundleVersion must grow before each
# distributed build, which is always a release with a new version (#53).
version="$(cat VERSION)"
for key in CFBundleShortVersionString CFBundleVersion; do
  grep -q "<key>$key</key><string>$version</string>" platform/macos/run.sh || {
    echo "platform/macos/run.sh: $key is not $version, the version in VERSION" >&2
    exit 1
  }
done

platform/macos/scripts/build-core.sh
# The git tests with macOS's git (ADR 0025, section 8). The macOS CI job runs
# only this script, so they run here as well as in scripts/check.sh. They
# fail, never skip, without git on PATH.
python3 -I scripts/check_test_run.py cargo core --locked -p leyline-core \
  --test git_two_people --test git_renames --test git_interrupt
python3 -I scripts/check_test_run.py cargo core --locked -p leyline-ffi --test git
platform/macos/scripts/build-vt.sh
# The RDP helper builds for real only against the FreeRDP prefix, which
# ordinary CI runs do not build (docs/rdp.md#building). With FREERDP_PREFIX
# set, lint it and run its unit tests here; without it, the workspace's
# steps in scripts/check.sh cover its stub.
if [ -n "${FREERDP_PREFIX:-}" ]; then
  (cd core && cargo clippy --locked -p leyline-rdp-helper --all-targets -- -D warnings)
  python3 -I scripts/check_test_run.py cargo core --locked -p leyline-rdp-helper
else
  echo "SKIPPED: the RDP helper's FreeRDP build and tests (no FREERDP_PREFIX)"
fi
# The GUI loops' launch guard (ADR 0027) and that every loop uses it. No
# GUI session or Debug app needed.
python3 -I platform/macos/scripts/test_launch_guard.py
# A test run that ends without its summary must fail, whatever its exit code
# (docs/testing.md#a-test-run-that-ends-early).
python3 -I scripts/test_check_test_run.py
(cd platform/macos && swift build)
python3 -I scripts/check_test_run.py swift platform/macos
cd platform/macos
# A release build must not contain the Debug automation (DebugBridge).
swift build -c release
if grep -aq LeylineDebugChannel "$(swift build -c release --show-bin-path)/Leyline"; then
  echo "The release build contains the Debug automation" >&2
  exit 1
fi
