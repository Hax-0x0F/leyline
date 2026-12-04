#!/bin/sh
# Signing settings of the macOS app: the one place that reads them. Source it
# (`. scripts/signing.sh`) with `signing_here` set to platform/macos, then call
# `signing_load`. run.sh and scripts/release.sh both do.
#
# Three values, each from the first of these that is set:
#   1. the environment: LEYLINE_SIGN_IDENTITY, LEYLINE_BUNDLE_ID,
#      LEYLINE_PROVISIONING_PROFILE
#   2. platform/macos/local.env, which Git ignores (see local.env.example)
#   3. the default: an ad hoc signature, com.example.leyline and no profile
# LEYLINE_SIGN_IDENTITY=- asks for the ad hoc signature even when local.env
# names an identity. LEYLINE_PROVISIONING_PROFILE=- asks for no profile even
# when local.env names one: scripts/release.sh package --unnotarized sets it,
# so a distributed build never carries a development profile.
#
# A fourth key, LEYLINE_RELEASE_SIGN_IDENTITY, is the identity of builds for
# other people (docs/signing.md#builds-for-other-people). Only
# scripts/release.sh reads it, through release_identity.
#
# After signing_load these are set:
#   sign_identity   "-" (ad hoc) or the 40-character hash of a listed identity
#   sign_kind       "adhoc", the text before the colon in the identity's
#                   name, for example "Apple Development", or "self-signed"
#                   for a name without a colon
#   sign_label      a short line for messages: never the full name
#   bundle_id       the release bundle id; the Debug one is "$bundle_id.debug"
#   sign_profile    the provisioning profile's path, or empty
#   release_identity  LEYLINE_RELEASE_SIGN_IDENTITY as written, or empty
#
# After signing_profile_entitlements (run.sh calls it for each build):
#   sign_entitlements  an entitlements file for the app, or empty
#
# The file is read as data, never run: only the four keys above are accepted.
# Nothing here reads a keychain beyond `security find-identity` and nothing
# exports a certificate or a key.

# shellcheck disable=SC2034  # the variables are read by the scripts that source this

signing_fail() {
  echo "signing: $*" >&2
  exit 2
}

# The value of one key in local.env, without quotes, or nothing.
signing_file_value() {
  [ -f "$1" ] || return 0
  sed -n "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*//p" "$1" | tail -n 1 |
    sed -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"
}

signing_load() {
  env_file="${LEYLINE_LOCAL_ENV:-${signing_here:?signing_here must be set}/local.env}"

  # Reject keys that nothing reads: a typo would otherwise be ignored and the
  # build would be signed ad hoc without a word.
  if [ -f "$env_file" ]; then
    bad="$(grep -v -E '^[[:space:]]*(#.*)?$|^[[:space:]]*(LEYLINE_SIGN_IDENTITY|LEYLINE_RELEASE_SIGN_IDENTITY|LEYLINE_BUNDLE_ID|LEYLINE_PROVISIONING_PROFILE)[[:space:]]*=' "$env_file" | head -n 1 || true)"
    [ -z "$bad" ] || signing_fail "$env_file: only LEYLINE_SIGN_IDENTITY, LEYLINE_RELEASE_SIGN_IDENTITY, LEYLINE_BUNDLE_ID and LEYLINE_PROVISIONING_PROFILE are accepted (see local.env.example)"
  fi

  sign_profile="${LEYLINE_PROVISIONING_PROFILE-}"
  [ -n "$sign_profile" ] || sign_profile="$(signing_file_value "$env_file" LEYLINE_PROVISIONING_PROFILE)"
  # "-" means no profile, whatever local.env says.
  [ "$sign_profile" != "-" ] || sign_profile=""
  release_identity="${LEYLINE_RELEASE_SIGN_IDENTITY-}"
  [ -n "$release_identity" ] || release_identity="$(signing_file_value "$env_file" LEYLINE_RELEASE_SIGN_IDENTITY)"
  if [ -n "$sign_profile" ] && [ ! -f "$sign_profile" ]; then
    signing_fail "LEYLINE_PROVISIONING_PROFILE is not a file: $sign_profile"
  fi

  wanted_identity="${LEYLINE_SIGN_IDENTITY-}"
  [ -n "$wanted_identity" ] || wanted_identity="$(signing_file_value "$env_file" LEYLINE_SIGN_IDENTITY)"
  wanted_id="${LEYLINE_BUNDLE_ID-}"
  [ -n "$wanted_id" ] || wanted_id="$(signing_file_value "$env_file" LEYLINE_BUNDLE_ID)"

  # Bundle id: reverse-DNS, at least two labels of letters, digits and hyphens.
  bundle_id="${wanted_id:-com.example.leyline}"
  if ! printf '%s' "$bundle_id" | grep -Eq '^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$'; then
    signing_fail "LEYLINE_BUNDLE_ID is not a reverse-DNS name such as com.example.app: $bundle_id"
  fi
  case "$bundle_id" in
  *.debug) signing_fail "LEYLINE_BUNDLE_ID must not end in .debug: the Debug app adds it" ;;
  esac
  if [ ${#bundle_id} -gt 120 ]; then signing_fail "LEYLINE_BUNDLE_ID is longer than 120 characters"; fi

  case "$wanted_identity" in
  "" | "-")
    sign_identity="-"
    sign_kind="adhoc"
    sign_label="ad hoc signature"
    ;;
  *)
    listing="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    # A 40-character hash, or the exact name in quotes. A renewed
    # certificate lists twice under one name, which codesign refuses as
    # ambiguous, so more than one hash is an error too.
    if printf '%s' "$wanted_identity" | grep -Eq '^[0-9A-Fa-f]{40}$'; then
      hashes="$(printf '%s\n' "$listing" | grep -i -F " $wanted_identity " | awk '{print $2}' | sort -u)"
    else
      hashes="$(printf '%s\n' "$listing" | grep -F "\"$wanted_identity\"" | awk '{print $2}' | sort -u)"
    fi
    count="$(printf '%s' "$hashes" | grep -c . || true)"
    [ "$count" -ge 1 ] || signing_fail "LEYLINE_SIGN_IDENTITY is not a valid code signing identity on this Mac (see: security find-identity -v -p codesigning). Use its name or hash, or - for an ad hoc signature."
    [ "$count" -eq 1 ] || signing_fail "LEYLINE_SIGN_IDENTITY matches $count identities: use the 40-character hash of one of them"
    sign_identity="$hashes"
    name="$(printf '%s\n' "$listing" | grep -F " $sign_identity " | sed -n 's/^[^"]*"\([^"]*\)".*/\1/p' | head -n 1)"
    # Apple's identities are named "Kind: Name (TEAM)". A self-signed
    # certificate has no colon, and its name stays out of messages.
    case "$name" in
    *:*) sign_kind="${name%%:*}" ;;
    *) sign_kind="self-signed" ;;
    esac
    sign_label="$sign_kind identity $(printf '%s' "$sign_identity" | cut -c1-8)"
    ;;
  esac
}

# A provisioning profile authorises the app's application identifier, the one
# entitlement that quick unlock needs: Apple's TN3137 says the data
# protection keychain, which items behind Touch ID need, takes its access
# groups from entitlements that "must be authorized by a provisioning
# profile" (read on 2026-12-04; docs/quick-unlock.md). Without a profile the
# app has no entitlements and quick unlock is off in that build.
#
# signing_profile_entitlements <bundle id of this build> <app> <work folder>
# checks the profile, embeds it in the app and writes the entitlements file.
# It sets sign_entitlements, or leaves it empty and says why when the build
# goes on without the profile.
signing_profile_entitlements() {
  sign_entitlements=""
  [ -n "$sign_profile" ] || return 0
  if [ "$sign_identity" = "-" ]; then
    echo "signing: ad hoc signature, so the provisioning profile is not used; quick unlock is off in this build" >&2
    return 0
  fi
  if [ "$sign_kind" = "Developer ID Application" ]; then
    echo "signing: a Developer ID profile is not wired yet; quick unlock is off in this build" >&2
    return 0
  fi
  decoded="$3/profile.plist"
  security cms -D -i "$sign_profile" >"$decoded" 2>/dev/null ||
    signing_fail "LEYLINE_PROVISIONING_PROFILE cannot be read as a provisioning profile"
  signing_profile_check "$decoded" "$1" || return 0
  cp "$sign_profile" "$2/Contents/embedded.provisionprofile"
  sign_entitlements="$3/app.entitlements"
  cat >"$sign_entitlements" <<ENTITLEMENTS
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.application-identifier</key><string>$profile_team.$1</string>
  <key>com.apple.developer.team-identifier</key><string>$profile_team</string>
</dict>
</plist>
ENTITLEMENTS
}

# signing_profile_check <decoded profile> <bundle id>: the profile is for
# macOS, its application identifier covers the bundle id, and it lists the
# signing identity's certificate. Sets profile_team. A profile for another
# bundle id is skipped with a message; a profile that cannot match this
# identity stops the build.
signing_profile_check() {
  buddy=/usr/libexec/PlistBuddy
  platform="$("$buddy" -c 'Print :Platform:0' "$1" 2>/dev/null || true)"
  [ "$platform" = "OSX" ] || signing_fail "LEYLINE_PROVISIONING_PROFILE is not a macOS profile"
  profile_team="$("$buddy" -c 'Print :TeamIdentifier:0' "$1" 2>/dev/null || true)"
  printf '%s' "$profile_team" | grep -Eq '^[A-Z0-9]{10}$' || signing_fail "LEYLINE_PROVISIONING_PROFILE has no team identifier"
  app_id="$("$buddy" -c 'Print :Entitlements:com.apple.application-identifier' "$1" 2>/dev/null || true)"
  case "$app_id" in
  "$profile_team.$2" | "$profile_team.*") ;;
  *)
    echo "signing: the provisioning profile is for another bundle id than $2; quick unlock is off in this build" >&2
    return 1
    ;;
  esac
  count="$(plutil -extract DeveloperCertificates raw -o - "$1" 2>/dev/null || echo 0)"
  i=0
  while [ "$i" -lt "$count" ]; do
    hash="$(plutil -extract "DeveloperCertificates.$i" raw -o - "$1" | base64 -D | shasum -a 1 | awk '{print toupper($1)}')"
    [ "$hash" = "$(printf '%s' "$sign_identity" | tr '[:lower:]' '[:upper:]')" ] && return 0
    i=$((i + 1))
  done
  signing_fail "LEYLINE_PROVISIONING_PROFILE does not list the certificate of LEYLINE_SIGN_IDENTITY"
}

# Signs one item. The ad hoc form stays what it always was. With an identity:
# Hardened Runtime, and a secure timestamp only for Developer ID, which needs
# Apple's server and is what notarisation requires. Apple Development
# signatures take no timestamp, so building needs no network.
# A second argument is an entitlements file for this item.
signing_sign() {
  if [ "$sign_identity" = "-" ]; then
    codesign --force --sign - "$1" >/dev/null
  elif [ "$sign_kind" = "Developer ID Application" ]; then
    codesign --force --sign "$sign_identity" --options runtime --timestamp "$1" >/dev/null
  elif [ -n "${2-}" ]; then
    codesign --force --sign "$sign_identity" --options runtime --timestamp=none --entitlements "$2" "$1" >/dev/null
  else
    codesign --force --sign "$sign_identity" --options runtime --timestamp=none "$1" >/dev/null
  fi
}
