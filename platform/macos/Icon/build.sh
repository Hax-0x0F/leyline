#!/bin/sh
# Compiles Leyline.icon into an asset catalogue and an .icns with Xcode's actool.
#   build.sh <output folder>
# Writes Assets.car and Leyline.icns there. run.sh calls it. Needs Xcode 26 or
# later; exit code 3 if actool is missing. See README.md.
set -eu
here="$(cd "$(dirname "$0")" && pwd -P)"
out="${1:?usage: build.sh <output folder>}"
if ! xcrun --find actool >/dev/null 2>&1; then
  echo "actool not found: install Xcode 26 or later" >&2
  exit 3
fi
mkdir -p "$out"
xcrun actool "$here/Leyline.icon" --compile "$out" \
  --output-format human-readable-text --notices --warnings --errors \
  --output-partial-info-plist "$out/icon-info.plist" \
  --app-icon Leyline --include-all-app-icons \
  --enable-on-demand-resources NO --development-region en \
  --target-device mac --minimum-deployment-target 26.0 --platform macosx >&2
[ -f "$out/Assets.car" ] && [ -f "$out/Leyline.icns" ]
