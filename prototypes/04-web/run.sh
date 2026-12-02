#!/bin/sh
# Prototype 4 (web panels) on macOS, with WKWebView. See README.md.
#
#   ./run.sh                automated tests with synthetic local servers
#   ./run.sh --update       the same, and replace results.md
#   ./run.sh build          build the app bundles only
#   ./run.sh google         opt-in: a person signs in to Google by hand
#   ./run.sh google-shared  opt-in: two resources share a store, a third does not
#   ./run.sh google-clear   remove every store of the Google test
set -eu
cd "$(dirname "$0")"

if [ "$(uname -s)" != Darwin ]; then
  echo "Prototype 4's test app needs macOS (WKWebView)." >&2
  exit 2
fi

# The build stays outside the repository, so that no linter reads SwiftPM's
# generated files.
build_dir="${TMPDIR:-/tmp}/leyline-p4-build"
id=com.example.leyline-p4
gid=com.example.leyline-p4-google
app="$build_dir/WebProbe.app"
gapp="$build_dir/WebProbe Google.app"
aid=com.example.leyline-p4-ats
aapp="$build_dir/WebProbe ATS.app"

bundle() { # path, bundle id, name, ATS key (yes or no)
  bin="$(swift build -c release --scratch-path "$build_dir/swiftpm" --show-bin-path)"
  rm -rf "$1"
  mkdir -p "$1/Contents/MacOS"
  ats=""
  if [ "$4" = yes ]; then
    # Without it, WKWebView refuses a certificate that Leyline's own trust
    # rule accepted (test A1 in the "ats" phase).
    ats="  <key>NSAppTransportSecurity</key><dict>
    <key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>"
  fi
  cp "$bin/WebProbe" "$1/Contents/MacOS/WebProbe"
  cat >"$1/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>WebProbe</string>
  <key>CFBundleIdentifier</key><string>$2</string>
  <key>CFBundleName</key><string>$3</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
$ats
</dict>
</plist>
PLIST
  # An ad hoc signature, for this computer only.
  codesign --force --sign - "$1" >/dev/null
}

build() {
  swift build -c release --scratch-path "$build_dir/swiftpm"
  bundle "$app" "$id" "WebProbe" yes
  bundle "$aapp" "$aid" "WebProbe ATS" no
  # The Google test uses no trust rules of its own, so it keeps ATS whole.
  bundle "$gapp" "$gid" "WebProbe Google" no
}

# Where WebKit and the URL loading system keep this app's data. Only the
# bundle's own folders, with the home folder shown as ~.
data_dirs() {
  for d in "$HOME/Library/WebKit/$1" "$HOME/Library/Caches/$1" \
    "$HOME/Library/HTTPStorages/$1" "$HOME/Library/HTTPStorages/$1.binarycookies" \
    "$HOME/Library/Saved Application State/$1.savedState"; do
    if [ -e "$d" ]; then
      find "$d" -maxdepth 6 | sed "s|^$HOME|~|" | sort
    fi
  done
}

remove_data() {
  for d in "$HOME/Library/WebKit/$1" "$HOME/Library/Caches/$1" \
    "$HOME/Library/HTTPStorages/$1" "$HOME/Library/HTTPStorages/$1.binarycookies" \
    "$HOME/Library/Saved Application State/$1.savedState"; do
    case "$d" in
    */"$1" | */"$1".*) rm -rf "$d" ;;
    esac
  done
}

case "${1:-}" in
build)
  build
  exit 0
  ;;
google | google-shared)
  build
  echo "Opening the manual Google test. The app reads and logs nothing from the page."
  if [ "$1" = google ]; then
    "$gapp/Contents/MacOS/WebProbe" --google
  else
    "$gapp/Contents/MacOS/WebProbe" --google --shared
  fi
  echo "Closed. The Google test's data stays on this Mac until: ./run.sh google-clear"
  exit 0
  ;;
google-clear)
  echo "Removing:"
  data_dirs "$gid"
  remove_data "$gid"
  echo "Done."
  exit 0
  ;;
"" | --update) ;;
*)
  echo "usage: $0 [--update|build|google|google-shared|google-clear]" >&2
  exit 2
  ;;
esac

# Two runs at once would share the app's data folders, and one run's cleanup
# would remove the other's stores in the middle of its tests.
if pgrep -f "$app/Contents/MacOS/WebProbe" >/dev/null; then
  echo "Another run of WebProbe is in progress. Wait for it to end." >&2
  exit 1
fi
build
run="$(mktemp -d "${TMPDIR:-/tmp}/leyline-p4.XXXXXX")"
pid=""
cleanup() {
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  rm -rf "$run"
}
trap cleanup EXIT INT TERM

python3 -I lab.py certs "$run"
python3 -I lab.py serve "$run" >"$run/serve.out" 2>&1 &
pid=$!
i=0
while [ ! -s "$run/lab.json" ]; do
  i=$((i + 1))
  if [ "$i" -gt 100 ]; then
    echo "The lab did not start:" >&2
    cat "$run/serve.out" >&2
    exit 1
  fi
  sleep 0.1
done

probe="$app/Contents/MacOS/WebProbe"
out="$run/results.jsonl"
"$aapp/Contents/MacOS/WebProbe" --lab "$run/lab.json" --phase ats --out "$out"
remove_data "$aid"
"$probe" --lab "$run/lab.json" --phase main --out "$out"
data_dirs "$id" >"$run/data-after-main.txt"
"$probe" --lab "$run/lab.json" --phase persist --out "$out"
"$probe" --lab "$run/lab.json" --phase cleanup --out "$out"
data_dirs "$id" >"$run/data-after-cleanup.txt"
remove_data "$id"
data_dirs "$id" >"$run/data-after-removal.txt"

kill "$pid"
wait "$pid" 2>/dev/null || true
pid=""
python3 -I lab.py report "$run" >"$run/results.md"
if [ "${1:-}" = --update ]; then
  cp "$run/results.md" results.md
  echo "Updated results.md"
else
  cat "$run/results.md"
fi
