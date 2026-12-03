#!/bin/sh
# Signing settings of the macOS app: the one place that reads them. Source it
# (`. scripts/signing.sh`) with `signing_here` set to platform/macos, then call
# `signing_load`. run.sh and scripts/release.sh both do.
#
# Two values, each from the first of these that is set:
#   1. the environment: LEYLINE_SIGN_IDENTITY, LEYLINE_BUNDLE_ID
#   2. platform/macos/local.env, which Git ignores (see local.env.example)
#   3. the default: an ad hoc signature and com.example.leyline
# LEYLINE_SIGN_IDENTITY=- asks for the ad hoc signature even when local.env
# names an identity.
#
# After signing_load these are set:
#   sign_identity   "-" (ad hoc) or the 40-character hash of a listed identity
#   sign_kind       "adhoc", or the text before the colon in the identity's
#                   name, for example "Apple Development"
#   sign_label      a short line for messages: never the full name
#   bundle_id       the release bundle id; the Debug one is "$bundle_id.debug"
#
# The file is read as data, never run: only the two keys above are accepted.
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
    bad="$(grep -v -E '^[[:space:]]*(#.*)?$|^[[:space:]]*(LEYLINE_SIGN_IDENTITY|LEYLINE_BUNDLE_ID)[[:space:]]*=' "$env_file" | head -n 1 || true)"
    [ -z "$bad" ] || signing_fail "$env_file: only LEYLINE_SIGN_IDENTITY and LEYLINE_BUNDLE_ID are accepted (see local.env.example)"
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
    sign_kind="${name%%:*}"
    sign_label="$sign_kind identity $(printf '%s' "$sign_identity" | cut -c1-8)"
    ;;
  esac
}

# Signs one item. The ad hoc form stays what it always was. With an identity:
# Hardened Runtime, and a secure timestamp only for Developer ID, which needs
# Apple's server and is what notarisation requires. Apple Development
# signatures take no timestamp, so building needs no network.
signing_sign() {
  if [ "$sign_identity" = "-" ]; then
    codesign --force --sign - "$1" >/dev/null
  elif [ "$sign_kind" = "Developer ID Application" ]; then
    codesign --force --sign "$sign_identity" --options runtime --timestamp "$1" >/dev/null
  else
    codesign --force --sign "$sign_identity" --options runtime --timestamp=none "$1" >/dev/null
  fi
}
