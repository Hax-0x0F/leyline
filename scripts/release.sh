#!/bin/sh
# shellcheck disable=SC2154,SC2034,SC1091  # package sources platform/macos/scripts/signing.sh
# Cut a release on main, in steps:
#   scripts/release.sh prepare   # next version from the commits, VERSION and a CHANGELOG draft
#   (a person edits CHANGELOG.md)
#   scripts/release.sh finish    # checks, the commit chore(release): X.Y.Z and the tag vX.Y.Z
#   scripts/release.sh publish   # push main and the tag, create the release on the host
#   scripts/release.sh package   # the macOS app, signed for distribution: stops with exit 3
# Only the user runs publish, or asks for it.
set -eu
cd "$(dirname "$0")/.."

cliff() {
    if command -v git-cliff >/dev/null 2>&1; then git-cliff "$@"; else uvx --quiet git-cliff@2.14.2 "$@"; fi
}
die() { echo "release: $*" >&2; exit 1; }

[ "$(git branch --show-current)" = main ] || die "run on main"

case "${1:-}" in
prepare)
    [ -z "$(git status --porcelain)" ] || die "the working tree is not clean"
    next=$(cliff --bumped-version 2>/dev/null)
    version=${next#v}
    printf '%s\n' "$version" > VERSION
    scripts/release-bump.sh "$version"
    draft=$(mktemp)
    cliff --unreleased --tag "v$version" --strip all > "$draft"
    # Insert the draft above the newest release section, below the header.
    awk -v draft="$draft" '
        !done && /^## \[/ { while ((getline l < draft) > 0) print l; print ""; done = 1 }
        { print }
        END { if (!done) { print ""; while ((getline l < draft) > 0) print l } }
    ' CHANGELOG.md > CHANGELOG.md.new
    mv CHANGELOG.md.new CHANGELOG.md
    rm -f "$draft"
    echo "Version $version drafted. Edit CHANGELOG.md, then run: scripts/release.sh finish"
    ;;
finish)
    version=$(cat VERSION)
    grep -q "^## \[$version\]" CHANGELOG.md || die "CHANGELOG.md has no section for $version"
    git tag -l "v$version" | grep -q . && die "tag v$version exists"
    scripts/check.sh
    git add -A
    git commit -m "chore(release): $version"
    git tag -a "v$version" -m "v$version"
    echo "Tagged v$version. Publish with: scripts/release.sh publish"
    ;;
publish)
    version=$(cat VERSION)
    notes=$(mktemp)
    awk -v v="$version" '
        $0 ~ "^## \\[" v "\\]" { on = 1; next }
        on && /^## \[/ { exit }
        on { print }
    ' CHANGELOG.md > "$notes"
    git push origin main "v$version"
    if [ -d .github/workflows ]; then
        gh release create "v$version" --title "v$version" --notes-file "$notes"
    else
        tea releases create --tag "v$version" --title "v$version" --note "$(cat "$notes")"
    fi
    rm -f "$notes"
    ;;
package)
    # The signing step. The identity comes from platform/macos/local.env or the
    # environment, the same as for run.sh (platform/macos/README.md#signing).
    signing_here="$PWD/platform/macos"
    . "$signing_here/scripts/signing.sh"
    signing_load
    if [ "$sign_kind" != "Developer ID Application" ]; then
        echo "release: no Developer ID Application identity is configured ($sign_label)." >&2
        echo "release: stopping before the build. Set LEYLINE_SIGN_IDENTITY in platform/macos/local.env." >&2
        exit 3
    fi
    platform/macos/run.sh --build-only
    echo "release: the app is signed with Developer ID, but notarisation is not wired yet." >&2
    echo "release: stopping here. Do not distribute this build." >&2
    exit 3
    ;;
*)
    sed -n '3,9p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
