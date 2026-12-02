#!/bin/sh
# Wraps the test app in an app bundle signed ad hoc with Hardened Runtime,
# and runs the headless hooks from inside the bundle (no window).
# libghostty-vt is linked statically: with Hardened Runtime, library
# validation refuses a separately signed dylib unless both carry the same
# Team ID, which ad hoc signatures do not have (tested 2026-12-02). An ad hoc
# signature is for this Mac only; Developer ID and notarization are not tested.
set -eu
cd "$(dirname "$0")"
# shellcheck source=SCRIPTDIR/env.sh
. ./env.sh

# A pkg-config file whose library directory holds only the static library.
static="$P16_WORK/vt-static"
rm -rf "$static"
mkdir -p "$static/lib/pkgconfig"
ln -s "$P16_VT_OUT/include" "$static/include"
cp "$P16_VT_OUT/lib/libghostty-vt.a" "$static/lib/"
cat >"$static/lib/pkgconfig/libghostty-vt.pc" <<PC
prefix=$static
includedir=\${prefix}/include
libdir=\${prefix}/lib
Name: ghostty-vt
Description: libghostty-vt, static, for prototype 16
Version: 1.0.2
Cflags: -I\${includedir} -DGHOSTTY_STATIC
Libs: -L\${libdir} -lghostty-vt
PC
export PKG_CONFIG_PATH="$static/lib/pkgconfig" P16_VT_OUT="$static"
swift build -c release --scratch-path "$P16_WORK/swiftpm-static" >&2
bin="$(swift build -c release --scratch-path "$P16_WORK/swiftpm-static" --show-bin-path)"
if otool -L "$bin/p16" | grep -q ghostty; then
  echo "package-app.sh: p16 still links libghostty-vt dynamically" >&2
  exit 1
fi
app="$P16_WORK/P16 Terminal.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin/p16" "$app/Contents/MacOS/p16"
strip -x "$app/Contents/MacOS/p16"
cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>p16</string>
  <key>CFBundleIdentifier</key><string>com.example.p16-terminal</string>
  <key>CFBundleName</key><string>P16 Terminal</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
codesign --force --options runtime --sign - "$app"
codesign --verify --strict --verbose=1 "$app"
codesign --display --verbose=2 "$app" 2>&1 | grep -E "flags|Signature"
echo "sizes: app $(du -sk "$app" | cut -f1) KiB, p16 $(stat -f %z "$app/Contents/MacOS/p16") bytes"
"$app/Contents/MacOS/p16" hooks "$PWD/server" | grep -c ' PASS '
