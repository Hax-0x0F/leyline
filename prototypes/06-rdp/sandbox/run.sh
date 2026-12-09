#!/bin/bash
# Spike: how the packaged app can confine the RDP helper. Builds a small app
# bundle with three helpers, signs everything ad hoc, runs each option and
# prints PASS, FAIL or INFO per check. See README.md.
#
#   ./run.sh          build and run every option
#   ./run.sh clean    remove the build, the work folder and the containers
set -euo pipefail
cd "$(dirname "$0")"
HERE=$(pwd)
BUILD="${TMPDIR:-/tmp}/leyline-sandbox-spike"
# The work folder is in the home folder on purpose: the helper must not read
# it, except the one folder that the app shares.
WORK="$HOME/Library/Caches/leyline-sandbox-spike"
APP="$BUILD/Spike.app"
ID=com.example.leyline.spike
CONTAINERS=("$HOME/Library/Containers/$ID.tool" "$HOME/Library/Containers/$ID.tool-noplist"
            "$HOME/Library/Containers/$ID.helper")

if [ "${1:-}" = clean ]; then
  rm -rf "$BUILD" "$WORK"
  for c in "${CONTAINERS[@]}"; do
    rm -rf "$c" 2>/dev/null || echo "could not remove $c (macOS may protect containers): remove it in Finder"
  done
  exit 0
fi

rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$BUILD/a-dir" \
  "$APP/Contents/XPCServices/$ID.helper.xpc/Contents/MacOS"
mkdir -p "$WORK/share-ext" "$WORK/share-bm"
echo "a file in the home folder" > "$WORK/home-file.txt"
echo "descriptor-ok" > "$WORK/passed.txt"
echo shared > "$WORK/share-ext/one.txt"
echo shared > "$WORK/share-bm/one.txt"

plist() { # id executable package-type extra
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$1</string>
<key>CFBundleExecutable</key><string>$2</string>
<key>CFBundlePackageType</key><string>$3</string>
<key>CFBundleName</key><string>$2</string>
<key>CFBundleVersion</key><string>1</string>
$4
</dict></plist>
EOF
}
ents() { # entitlement keys set to true
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict>\n'
  for k in "$@"; do printf '<key>%s</key><true/>\n' "$k"; done
  printf '</dict></plist>\n'
}

CC=(clang -fobjc-arc -Wall -Wno-deprecated-declarations -O1 -mmacosx-version-min=26.0)
LIB=(-L"$APP/Contents/Frameworks" -lspike)
FW=(-framework Foundation -framework AppKit -framework IOSurface -framework VideoToolbox -framework CoreMedia -framework CoreVideo)

plist "$ID" spike-app APPL "" > "$APP/Contents/Info.plist"
plist "$ID.tool" spike-tool APPL "" > "$BUILD/tool-Info.plist"
plist "$ID.helper" spike-xpc 'XPC!' \
  '<key>XPCService</key><dict><key>ServiceType</key><string>Application</string></dict>' \
  > "$APP/Contents/XPCServices/$ID.helper.xpc/Contents/Info.plist"
# Spike only: an ad hoc signature has no Team ID, and Hardened Runtime then
# refuses the bundle's own library ("different Team IDs"). The app's real
# identity would sign the libraries instead (platform/macos/freerdp/README.md).
DLV=com.apple.security.cs.disable-library-validation
ents "$DLV" > "$BUILD/plain.entitlements"
ents com.apple.security.app-sandbox "$DLV" > "$BUILD/sandbox.entitlements"
# The two variants that must not start get no library and no extra key, so
# that only secinit decides.
ents com.apple.security.app-sandbox > "$BUILD/sandbox-only.entitlements"
ents com.apple.security.app-sandbox com.apple.security.inherit > "$BUILD/inherit.entitlements"

M="$APP/Contents/MacOS"
echo 'int spike_answer(void) { return 42; }' > "$BUILD/lib.c"
clang -dynamiclib -mmacosx-version-min=26.0 -install_name @rpath/libspike.dylib \
  -o "$APP/Contents/Frameworks/libspike.dylib" "$BUILD/lib.c"
"${CC[@]}" -o "$M/spike-app" app.m "${FW[@]}"
# The same helper, four times: A (Seatbelt), C with an embedded Info.plist,
# C without one, and C with the inherit entitlement.
"${CC[@]}" -o "$M/tool-a" tool.m probes.m "${FW[@]}" "${LIB[@]}" -Wl,-rpath,@executable_path/../Frameworks
"${CC[@]}" -o "$M/tool-c" tool.m probes.m "${FW[@]}" "${LIB[@]}" -Wl,-rpath,@executable_path/../Frameworks -Wl,-sectcreate,__TEXT,__info_plist,"$BUILD/tool-Info.plist"
"${CC[@]}" -DSPIKE_NO_LIB -o "$M/tool-c-noplist" tool.m probes.m "${FW[@]}"
"${CC[@]}" -DSPIKE_NO_LIB -o "$M/tool-c-inherit" tool.m probes.m "${FW[@]}" -Wl,-sectcreate,__TEXT,__info_plist,"$BUILD/tool-Info.plist"
"${CC[@]}" -o "$APP/Contents/XPCServices/$ID.helper.xpc/Contents/MacOS/spike-xpc" service.m probes.m "${FW[@]}" "${LIB[@]}" -Wl,-rpath,@executable_path/../../../../Frameworks

# Inside out, ad hoc, Hardened Runtime everywhere, as platform/macos signs.
S=(codesign -s - -f -o runtime)
codesign -s - -f "$APP/Contents/Frameworks/libspike.dylib"
"${S[@]}" -i "$ID.tool-a" --entitlements "$BUILD/plain.entitlements" "$M/tool-a"
"${S[@]}" -i "$ID.tool" --entitlements "$BUILD/sandbox.entitlements" "$M/tool-c"
"${S[@]}" -i "$ID.tool-noplist" --entitlements "$BUILD/sandbox-only.entitlements" "$M/tool-c-noplist"
"${S[@]}" -i "$ID.tool" --entitlements "$BUILD/inherit.entitlements" "$M/tool-c-inherit"
"${S[@]}" --entitlements "$BUILD/sandbox.entitlements" "$APP/Contents/XPCServices/$ID.helper.xpc"
"${S[@]}" "$APP"
codesign --verify --strict "$APP"

echo "== macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)), $(date +%F)"
for t in tool-a tool-c tool-c-noplist tool-c-inherit; do
  echo "== signature $t: $(codesign -d --entitlements - --xml "$M/$t" 2>/dev/null | tr -d '\n' | grep -o 'com.apple.security[a-z.-]*' | tr '\n' ' ')"
done

status=0
run() { echo "== \$ $*"; "$@" || status=1; }
# Unconfined, for reference: what each probe does without any sandbox.
# Its must-fail checks fail by design.
echo "== \$ $M/spike-app spawn none $M/tool-a --work $WORK"
"$M/spike-app" spawn none "$M/tool-a" --work "$WORK" || true
# A: today's way. The real helper.sb, with the extension class it expects.
run "$M/spike-app" spawn a-seatbelt "$M/tool-a" --work "$WORK" \
  --ext-class leyline.rdp.drive \
  --seatbelt "$HERE/../../../core/crates/leyline-rdp-helper/helper.sb" --dir "$BUILD/a-dir" --libroot "$(cd "$APP/Contents/Frameworks" && pwd -P)"
# C: App Sandbox in the helper's own signature, started by the unsandboxed app.
run "$M/spike-app" spawn c-sandbox "$M/tool-c" --work "$WORK"
# C without an embedded Info.plist: secinit finds no bundle id for the container.
run "$M/spike-app" spawn c-noplist "$M/tool-c-noplist" --work "$WORK" --expect-crash
# C with com.apple.security.inherit, which needs a sandboxed parent.
run "$M/spike-app" spawn c-inherit "$M/tool-c-inherit" --work "$WORK" --expect-crash
# B: an XPC service in the bundle.
run "$M/spike-app" xpc --work "$WORK"
echo "== containers:"
for c in "${CONTAINERS[@]}"; do [ -d "$c" ] && echo "  $c" || true; done
exit $status
