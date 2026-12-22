#!/bin/sh
# shellcheck disable=SC2154,SC2034,SC1091  # package sources platform/macos/scripts/signing.sh
# Cut a release on main, in steps:
#   scripts/release.sh prepare   # next version from the commits, VERSION and a CHANGELOG draft
#   (a person edits CHANGELOG.md)
#   scripts/release.sh finish    # checks, the commit chore(release): X.Y.Z and the tag vX.Y.Z
#   scripts/release.sh publish   # push main and the tag, create the release on the host
#   scripts/release.sh package   # the macOS app, signed with Developer ID: stops with exit 3
#   scripts/release.sh package --unnotarized [--dry-run]
#                                # zip, SHA-256 and release notes in dist/, no notarisation
# Only the user runs publish, or asks for it.
set -eu
cd "$(dirname "$0")/.."

cliff() {
    if command -v git-cliff >/dev/null 2>&1; then git-cliff "$@"; else uvx --quiet git-cliff@2.14.2 "$@"; fi
}
die() { echo "release: $*" >&2; exit 1; }

# package --dry-run is the only mode that may run elsewhere: it signs ad hoc and
# its files are not for distribution.
case " $* " in
*" --dry-run "*) ;;
*) [ "$(git branch --show-current)" = main ] || die "run on main" ;;
esac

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
    git push --atomic origin main "v$version"
    if [ -d .github/workflows ]; then
        gh release create "v$version" --title "v$version" --notes-file "$notes"
    else
        tea releases create --tag "v$version" --title "v$version" --note "$(cat "$notes")"
    fi
    rm -f "$notes"
    ;;
package)
    shift
    unnotarized=false
    dry_run=false
    for arg in "$@"; do
        case "$arg" in
        --unnotarized) unnotarized=true ;;
        --dry-run) dry_run=true ;;
        *) die "package: unknown option $arg" ;;
        esac
    done
    [ "$dry_run" = false ] || [ "$unnotarized" = true ] || die "package: --dry-run goes with --unnotarized"
    # The signing step. The identity comes from platform/macos/local.env or the
    # environment, the same as for run.sh (platform/macos/docs/signing.md).
    signing_here="$PWD/platform/macos"
    . "$signing_here/scripts/signing.sh"
    signing_load
    if [ "$unnotarized" = false ]; then
        if [ "$sign_kind" != "Developer ID Application" ]; then
            echo "release: no Developer ID Application identity is configured ($sign_label)." >&2
            echo "release: stopping before the build. Set LEYLINE_SIGN_IDENTITY in platform/macos/local.env." >&2
            exit 3
        fi
        platform/macos/run.sh --build-only
        echo "release: the app is signed with Developer ID, but notarisation is not wired yet." >&2
        echo "release: stopping here. Do not distribute this build." >&2
        exit 3
    fi

    # Unnotarized release (docs/adr/0007, "macOS distribution before Developer
    # ID"): the maintainer's stable certificate, no provisioning profile.
    version=$(cat VERSION)
    if [ "$dry_run" = true ]; then
        suffix="-dry-run"
        export LEYLINE_SIGN_IDENTITY=-
    else
        suffix=""
        if [ -z "$release_identity" ]; then
            echo "release: LEYLINE_RELEASE_SIGN_IDENTITY is not set." >&2
            echo "release: stopping before the build. Name your release certificate in platform/macos/local.env" >&2
            echo "release: (platform/macos/docs/signing.md#builds-for-other-people)." >&2
            exit 3
        fi
        # The placeholder bundle id is for CI and local builds. A build for
        # other people keeps its id: a later change empties their local state
        # (platform/macos/docs/signing.md).
        if [ "$bundle_id" = com.example.leyline ]; then
            echo "release: LEYLINE_BUNDLE_ID is the placeholder com.example.leyline." >&2
            echo "release: stopping before the build. Set the id you mean to ship in platform/macos/local.env" >&2
            echo "release: (platform/macos/docs/signing.md#builds-for-other-people)." >&2
            exit 3
        fi
        export LEYLINE_SIGN_IDENTITY="$release_identity"
        # signing_load refuses an identity that `security find-identity -v` does
        # not list. A self-signed certificate is listed only once it is trusted
        # for code signing, so say that instead of exit 2.
        if ! problem=$(LEYLINE_PROVISIONING_PROFILE=- signing_load 2>&1); then
            echo "$problem" >&2
            echo "release: LEYLINE_RELEASE_SIGN_IDENTITY must name a certificate that" >&2
            echo "release: security find-identity -v -p codesigning lists. A self-signed one needs" >&2
            echo "release: trust for Code Signing (platform/macos/docs/signing.md#builds-for-other-people)." >&2
            exit 3
        fi
    fi
    # No profile in a build for other people: a development profile would only
    # make it fail on their Macs. "-" overrides local.env.
    export LEYLINE_PROVISIONING_PROFILE=-
    signing_load
    if [ "$dry_run" = false ]; then
        [ "$sign_kind" != adhoc ] || die "package: the release identity resolved to an ad hoc signature"
        [ -z "$(git status --porcelain)" ] || die "package: the working tree is not clean"
        [ "$(git rev-parse HEAD)" = "$(git rev-parse -q --verify "refs/tags/v$version^{commit}" || true)" ] ||
            die "package: HEAD is not the commit tagged v$version (run finish first)"
    fi
    grep -q "<key>CFBundleShortVersionString</key><string>$version</string>" platform/macos/run.sh ||
        die "package: platform/macos/run.sh does not carry version $version"

    platform/macos/run.sh --build-only
    app="$PWD/platform/macos/.build/Leyline.app"
    [ -d "$app" ] || die "package: $app was not built"

    # What a person who downloads the zip gets must hold: signed, Hardened
    # Runtime, no profile, no entitlements.
    codesign --verify --deep --strict "$app"
    flags=$(codesign -dv "$app" 2>&1 | grep -o 'flags=[^ ]*' || true)
    case "$flags" in
    *runtime*) ;;
    *) [ "$dry_run" = true ] || die "package: the app has no Hardened Runtime ($flags)" ;;
    esac
    [ ! -e "$app/Contents/embedded.provisionprofile" ] || die "package: the app carries a provisioning profile"
    entitlements=$(codesign -d --entitlements - "$app" 2>/dev/null | wc -c | tr -d ' ')
    [ "$entitlements" -le 0 ] || die "package: the app carries entitlements"

    out="$PWD/dist"
    mkdir -p "$out"
    name="Leyline-$version-macos$suffix"
    zip="$name.zip"
    rm -f "$out/$zip" "$out/$zip.sha256" "$out/$name-release-notes.md" "$out/$name-spctl.txt"

    # Gatekeeper is expected to reject an unnotarized app. That is recorded, not
    # an error: it is why the release notes carry the quarantine steps.
    if spctl --assess --type execute --verbose=4 "$app" >"$out/$name-spctl.txt" 2>&1; then
        verdict="accepted"
    else
        verdict="rejected, as expected for an unnotarized app"
    fi

    ditto -c -k --keepParent "$app" "$out/$zip"
    # From inside dist/, so that `shasum -a 256 -c` works for the person who
    # downloads both files into one folder.
    (cd "$out" && shasum -a 256 "$zip" >"$zip.sha256")
    sha=$(cut -d' ' -f1 "$out/$zip.sha256")
    min_macos=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$app/Contents/Info.plist")
    min_macos=${min_macos%%.*}
    sed -e "s/@VERSION@/$version/g" -e "s/@ZIP@/$zip/g" -e "s/@SHA256@/$sha/g" \
        -e "s/@MACOS@/$min_macos/g" scripts/release-notes-unnotarized.tmpl >"$out/$name-release-notes.md"
    if [ "$dry_run" = true ]; then
        printf '%s\n' "" "DRY RUN: signed ad hoc. Do not distribute this build." >>"$out/$name-release-notes.md"
    fi

    case "$flags" in
    *runtime*) hardened="Hardened Runtime" ;;
    *) hardened="no Hardened Runtime (dry run)" ;;
    esac
    echo "release: $sign_label, no provisioning profile, $hardened"
    echo "release: signature verified (codesign --verify --deep --strict)"
    echo "release: Gatekeeper (spctl --assess): $verdict; see dist/$name-spctl.txt"
    echo "release: dist/$zip"
    echo "release: dist/$zip.sha256 ($sha)"
    echo "release: dist/$name-release-notes.md (a draft: a person edits it)"
    ;;
*)
    sed -n '3,11p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
