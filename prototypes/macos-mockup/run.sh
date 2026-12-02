#!/bin/sh
# Builds the mock-up as a local app bundle and opens it.
#   ./run.sh          system language
#   ./run.sh pl       Polish
#   ./run.sh en       English
#   ./run.sh build    build only
set -eu
cd "$(dirname "$0")"

swift build -c release
bin="$(swift build -c release --show-bin-path)"
# The dSYM is not needed, and its relocation .yml file would reach the repo's
# YAML check, which does not skip Git-ignored folders.
rm -rf "$bin/LeylineMockup.dSYM"
app=".build/Leyline Mock-up.app"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/LeylineMockup" "$app/Contents/MacOS/LeylineMockup"
cp -R "$bin/LeylineMockup_LeylineMockup.bundle" "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>LeylineMockup</string>
  <key>CFBundleIdentifier</key><string>com.example.leyline-mockup</string>
  <key>CFBundleName</key><string>Leyline Mock-up</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>pl</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
# An ad hoc signature, for this computer only.
codesign --force --sign - "$app" >/dev/null 2>&1 || true

case "${1:-}" in
build) echo "Built: $app" ;;
en | pl) open -n "$app" --args -AppleLanguages "($1)" ;;
"") open -n "$app" ;;
*)
  echo "usage: $0 [en|pl|build]" >&2
  exit 2
  ;;
esac
