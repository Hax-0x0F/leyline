#!/bin/sh
# A synthetic "server" for typing tests in the app, run on a local PTY.
#   echo-keys.sh <key log>
# Shows a prompt, echoes every byte it receives, and appends each byte as hex
# to <key log>, one line per Return. The log shows exactly what a program on
# the server would get: a lost or doubled key, or a stray escape, is in it.
set -eu
log="$1"
: >"$log"
saved="$(stty -g)"
trap 'stty "$saved"' EXIT
stty -echo -icanon -icrnl min 1 time 0
printf 'p16$ '
line=""
while :; do
  byte="$(dd bs=1 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')"
  [ -n "$byte" ] || exit 0
  if [ "$byte" = 0d ]; then
    printf '%s\n' "$line" >>"$log"
    line=""
    printf '\r\np16$ '
  else
    line="$line$byte"
    # The format is only an octal escape made from od's hex digits, which is
    # how a POSIX shell writes one arbitrary byte.
    # shellcheck disable=SC2059
    printf "\\$(printf '%03o' "0x$byte")"
  fi
done
