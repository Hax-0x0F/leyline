#!/bin/sh
# Builds Leyline for macOS and opens it.
#
#   ./run.sh                 build a release app and open it
#   ./run.sh --debug         build a Debug app, which scripts/ui.sh can drive
#   ./run.sh --build-only    build, do not open
#   ./run.sh [--debug] -- <arguments for the app>
#        for example: -- -AppleLanguages '(pl)'
#
# Needs Xcode (Swift 6.2 or later), and rustup or Rust 1.100.1. See README.md.
set -eu
here="$(cd "$(dirname "$0")" && pwd -P)"
cd "$here"

config=release
open_app=true
while [ $# -gt 0 ]; do
  case "$1" in
  --debug) config=debug ;;
  --build-only) open_app=false ;;
  --) shift; break ;;
  -h | --help) sed -n '2,10p' "$0"; exit 0 ;;
  *) echo "unknown option: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done

scripts/build-core.sh
scripts/build-vt.sh
swift build -c "$config"
bin="$(swift build -c "$config" --show-bin-path)"

if [ "$config" = debug ]; then
  app="$here/.build/Leyline Debug.app"
  name="Leyline Debug"
  id="com.example.leyline.debug"
else
  app="$here/.build/Leyline.app"
  name="Leyline"
  id="com.example.leyline"
fi

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"
cp "$bin/Leyline" "$app/Contents/MacOS/Leyline"
# The vault helper and OpenSSH's askpass helper, which the app starts.
cp "$here/.build/leyline-ffi/bin/leyline-vault-helper" "$here/.build/leyline-ffi/bin/leyline-askpass" \
  "$app/Contents/Helpers/"
cp -R "$bin/Leyline_Leyline.bundle" "$app/Contents/Resources/"
# The synthetic example workspace, offered when no workspace is open.
cp -R "$here/fixtures/example-workspace" "$app/Contents/Resources/Example Workspace"
# The text of the system's question about the local network, in English and
# Polish (Info.plist's own strings are localised here, not in a catalogue).
mkdir -p "$app/Contents/Resources/en.lproj" "$app/Contents/Resources/pl.lproj"
printf '"NSLocalNetworkUsageDescription" = "Leyline opens the web panels of devices on your local network.";\n' \
  >"$app/Contents/Resources/en.lproj/InfoPlist.strings"
printf '"NSLocalNetworkUsageDescription" = "Leyline otwiera panele WWW urządzeń w Twojej sieci lokalnej.";\n' \
  >"$app/Contents/Resources/pl.lproj/InfoPlist.strings"
# Licence notices of the terminal library and what is linked into it.
cp -R "$here/.build/ghostty-vt/licenses" "$app/Contents/Resources/Licenses"

debug_keys=""
if [ "$config" = debug ]; then
  # A channel for this checkout only, so scripts/ui.sh never drives the
  # Debug app of another checkout.
  channel="$(printf '%s' "$here" | shasum -a 256 | cut -c1-12)"
  debug_keys="<key>LeylineDebugChannel</key><string>$channel</string>
  <key>LeylineDebugOutput</key><string>$here/.build/ui</string>"
fi

# NSAllowsArbitraryLoadsInWebContent lets the web tab's own trust rules
# decide: without it, WebKit refuses a certificate that Leyline accepted and
# every plain HTTP page (prototype 4, A1 to A3). It applies to web views only;
# the tab keeps the system's checks for every host without a rule.
cat >"$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Leyline</string>
  <key>CFBundleIdentifier</key><string>$id</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundleDisplayName</key><string>$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>pl</string></array>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>
  <key>NSLocalNetworkUsageDescription</key><string>Leyline opens the web panels of devices on your local network.</string>
  $debug_keys
</dict>
</plist>
PLIST
# An ad hoc signature, for this computer only: the helpers first, then the
# bundle.
for helper in "$app/Contents/Helpers/"*; do codesign --force --sign - "$helper" >/dev/null; done
codesign --force --sign - "$app" >/dev/null
echo "Built: $app"

if [ "$open_app" = true ]; then
  open -n "$app" --args "$@"
fi
