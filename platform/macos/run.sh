#!/bin/sh
# shellcheck disable=SC2154,SC2034  # the variables come from scripts/signing.sh
# Builds Leyline for macOS and opens it.
#
#   ./run.sh                 build a release app and open it
#   ./run.sh --debug         build a Debug app, which scripts/ui.sh can drive
#   ./run.sh --build-only    build, do not open
#   ./run.sh [--debug] -- <arguments for the app>
#        for example: -- -AppleLanguages '(pl)'
#
# Needs Xcode (Swift 6.2 or later), and rustup or Rust 1.100.1. See README.md.
#
# Signing identity and bundle id come from the environment or local.env, which
# Git ignores, and default to an ad hoc signature and com.example.leyline
# (README.md#signing, docs/signing.md, scripts/signing.sh).
set -eu
here="$(cd "$(dirname "$0")" && pwd -P)"
cd "$here"
signing_here="$here"
# shellcheck disable=SC1091  # sourced, as is its file: scripts/signing.sh
. "$here/scripts/signing.sh"
signing_load

config=release
open_app=true
while [ $# -gt 0 ]; do
  case "$1" in
  --debug) config=debug ;;
  --build-only) open_app=false ;;
  --) shift; break ;;
  -h | --help) sed -n '3,11p' "$here/run.sh"; exit 0 ;;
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
  id="$bundle_id.debug"
else
  app="$here/.build/Leyline.app"
  name="Leyline"
  id="$bundle_id"
fi

work_icon="$(mktemp -d)"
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
printf '"NSLocalNetworkUsageDescription" = "Leyline opens the web panels of devices on your local network.";\n"Leyline Workspace File" = "Leyline Workspace File";\n' \
  >"$app/Contents/Resources/en.lproj/InfoPlist.strings"
printf '"NSLocalNetworkUsageDescription" = "Leyline otwiera panele WWW urządzeń w Twojej sieci lokalnej.";\n"Leyline Workspace File" = "Plik obszaru roboczego Leyline";\n' \
  >"$app/Contents/Resources/pl.lproj/InfoPlist.strings"
# The app icon: Icon/Leyline.icon compiled by Xcode's actool into the asset
# catalogue (Liquid Glass, dark appearance) and an .icns for the Finder.
Icon/build.sh "$work_icon"
cp "$work_icon/Assets.car" "$work_icon/Leyline.icns" "$app/Contents/Resources/"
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

# A .leyline file (ADR 0015) is a document that Leyline edits, so the Finder
# and the Dock open it here. Its type is exported under the bundle id, which
# is defined only in scripts/signing.sh.
uti="$id.workspace-file"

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
  <key>CFBundleIconFile</key><string>Leyline</string>
  <key>CFBundleIconName</key><string>Leyline</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundleDisplayName</key><string>$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2.0</string>
  <key>CFBundleVersion</key><string>0.2.0</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>pl</string></array>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>
  <key>NSLocalNetworkUsageDescription</key><string>Leyline opens the web panels of devices on your local network.</string>
  <key>UTExportedTypeDeclarations</key><array><dict>
    <key>UTTypeIdentifier</key><string>$uti</string>
    <key>UTTypeDescription</key><string>Leyline Workspace File</string>
    <key>UTTypeConformsTo</key><array><string>public.data</string><string>public.archive</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>leyline</string></array></dict>
  </dict></array>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Leyline Workspace File</string>
    <key>CFBundleTypeRole</key><string>Editor</string>
    <key>LSHandlerRank</key><string>Owner</string>
    <key>LSItemContentTypes</key><array><string>$uti</string></array>
  </dict></array>
  $debug_keys
</dict>
</plist>
PLIST
# Signing: the helpers first, then the bundle, so the bundle's seal covers
# signed helpers. Ad hoc by default, for this computer only (CI does this);
# with an identity from signing.sh, Hardened Runtime.
#
# No entitlements by default; each reason is in ADR 0007 or here:
#  - no App Sandbox (ADR 0007): the app starts ssh, sftp, bw and the vault
#    helper, and reads folders the person chose;
#  - no JIT, no unsigned memory, no DYLD variables: WebKit's JIT runs in
#    WebKit's own processes, and libghostty-vt is linked statically
#    (docs/prototypes/12-to-16.md: Hardened Runtime refuses a
#    separately signed library from another Team ID);
#  - no keychain-access-groups: the local state items are found by service
#    and account in the login keychain, and quick unlock uses the app's
#    default access group, its application identifier.
# With LEYLINE_PROVISIONING_PROFILE, the app alone gets two entitlements
# that the profile authorises: com.apple.application-identifier, which
# gives it a data protection keychain access group for quick unlock's items
# behind Touch ID (docs/quick-unlock.md), and com.apple.developer.team-
# identifier, which goes with it. The helpers get none.
# Local Network needs no entitlement, only NSLocalNetworkUsageDescription.
work="$(mktemp -d)"
trap 'rm -rf "$work" "$work_icon"' EXIT
signing_profile_entitlements "$id" "$app" "$work"
for helper in "$app/Contents/Helpers/"*; do signing_sign "$helper"; done
signing_sign "$app" "$sign_entitlements"
[ -z "$sign_entitlements" ] || sign_label="$sign_label, provisioning profile"
codesign --verify --strict --deep "$app"
if [ "$config" = release ] && grep -aq LeylineDebugChannel "$app/Contents/MacOS/Leyline"; then
  echo "The release app contains the Debug automation" >&2
  exit 1
fi
echo "Built: $app ($id, $sign_label)"

if [ "$open_app" = true ]; then
  open -n "$app" --args "$@"
fi
