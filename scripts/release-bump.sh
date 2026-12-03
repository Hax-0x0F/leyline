#!/bin/sh
# Called by scripts/release.sh with the new version (X.Y.Z). Writes it into every
# file that holds the version besides VERSION:
#   core/Cargo.toml                 [workspace.package] version, shared by all crates
#   core/Cargo.lock                 the workspace crates' entries, refreshed offline
#   platform/macos/run.sh           CFBundleShortVersionString of the generated Info.plist
# Not wired yet: notarisation and a build number (CFBundleVersion stays 1), and the GNOME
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
sed -i.bak "s|<key>CFBundleShortVersionString</key><string>[^<]*</string>|<key>CFBundleShortVersionString</key><string>$version</string>|" platform/macos/run.sh
rm -f core/Cargo.toml.bak platform/macos/run.sh.bak

(cd core && cargo update --workspace --offline)

grep -q "^version = \"$version\"" core/Cargo.toml || { echo "release-bump: core/Cargo.toml was not updated" >&2; exit 1; }
grep -q "<string>$version</string>" platform/macos/run.sh || { echo "release-bump: platform/macos/run.sh was not updated" >&2; exit 1; }
