#!/bin/sh
# Called by scripts/release.sh with the new version (X.Y.Z). Writes it into every
# file that holds the version besides VERSION:
#   core/Cargo.toml                 [workspace.package] version, shared by all crates
#   core/Cargo.lock                 the workspace crates' entries (the [[package]] blocks
#                                   with no `source`), edited as text: no network, no cache
#   platform/macos/run.sh           CFBundleShortVersionString and CFBundleVersion of the
#                                   generated Info.plist, both the version: Apple's rule for
#                                   macOS is one to three period-separated integers that
#                                   increase before each distributed build, and every
#                                   distributed build is a release with a new version
# Not wired yet: notarisation, and the GNOME
# and KDE shells, which do not exist yet. Signing is wired: scripts/release.sh package
# builds with the Developer ID identity from platform/macos/local.env and stops, exit 3,
# at notarisation, or earlier when no such identity is configured.
set -eu
cd "$(dirname "$0")/.."
version="$1"
case "$version" in
    [0-9]*.[0-9]*.[0-9]*) ;;
    *) echo "release-bump: not a version: $version" >&2; exit 2 ;;
esac

sed -i.bak "/^\[workspace.package\]/,/^\[/ s/^version = \".*\"/version = \"$version\"/" core/Cargo.toml
sed -i.bak \
    -e "s|<key>CFBundleShortVersionString</key><string>[^<]*</string>|<key>CFBundleShortVersionString</key><string>$version</string>|" \
    -e "s|<key>CFBundleVersion</key><string>[^<]*</string>|<key>CFBundleVersion</key><string>$version</string>|" \
    platform/macos/run.sh
rm -f core/Cargo.toml.bak platform/macos/run.sh.bak

# Edit core/Cargo.lock as text. `cargo update --workspace` needs a registry cache even
# offline, which a fresh machine or CI runner lacks. A [[package]] block without a
# `source` line is a crate of this repository, so only its `version` line changes.
lock=core/Cargo.lock
lock_new="$lock.new"
awk -v v="$version" '
    function flush(   i) {
        for (i = 1; i <= n; i++) {
            if (!has_source && buf[i] ~ /^version = "/) buf[i] = "version = \"" v "\""
            print buf[i]
        }
        n = 0; has_source = 0
    }
    /^\[\[package\]\]/ { flush() }
    { buf[++n] = $0 }
    /^source = / { has_source = 1 }
    END { flush() }
' "$lock" >"$lock_new"

# Every workspace crate holds the new version, and nothing else changed: the only
# differing lines are `version = ` lines, as many added as removed.
awk -v v="$version" '
    function check() {
        if (in_pkg && !has_source && ver != "version = \"" v "\"") bad = 1
        if (in_pkg && !has_source) nlocal++
        in_pkg = 0; has_source = 0; ver = ""
    }
    /^\[\[package\]\]/ { check(); in_pkg = 1 }
    /^source = / { has_source = 1 }
    /^version = / && ver == "" { ver = $0 }
    END { check(); exit (bad || nlocal == 0) }
' "$lock_new" || { rm -f "$lock_new"; echo "release-bump: a workspace crate in $lock is not at $version" >&2; exit 1; }
other="$(diff "$lock" "$lock_new" | grep -E '^[<>]' | grep -Evc '^[<>] version = "' || true)"
if [ "$other" != 0 ]; then
    rm -f "$lock_new"
    echo "release-bump: $lock would change beyond version lines" >&2
    exit 1
fi
mv "$lock_new" "$lock"

grep -q "^version = \"$version\"" core/Cargo.toml || { echo "release-bump: core/Cargo.toml was not updated" >&2; exit 1; }
for key in CFBundleShortVersionString CFBundleVersion; do
    grep -q "<key>$key</key><string>$version</string>" platform/macos/run.sh ||
        { echo "release-bump: $key in platform/macos/run.sh was not updated" >&2; exit 1; }
done
