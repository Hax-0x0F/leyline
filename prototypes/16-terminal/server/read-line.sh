#!/bin/sh
# A synthetic "server" for prototype 16, run on a local PTY. Never a real host.
#   read-line.sh <capture file> <prompt> [bracketed]
# Prints <prompt>, turns echo and line editing off like a password prompt,
# and records every byte it receives, as hex, until Return (CR or LF). With
# "bracketed", it first turns bracketed paste on (CSI ? 2004 h), as a shell
# that uses it would. The capture shows exactly what a program such as sudo
# would get: any paste marker or other byte would be in it.
set -eu
capture="$1"
prompt="$2"
if [ "${3:-}" = bracketed ]; then
  printf '\033[?2004h'
fi
printf '%s' "$prompt"
saved="$(stty -g)"
stty -echo -icanon -icrnl min 1 time 0
hex=""
while :; do
  byte="$(dd bs=1 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')"
  case "$byte" in
  0d | 0a | "") break ;;
  *) hex="$hex$byte" ;;
  esac
done
stty "$saved"
printf '\033[?2004l'
printf '%s\n' "$hex" >"$capture.part"
mv "$capture.part" "$capture"
printf '\r\nreceived %s bytes\r\n' "$((${#hex} / 2))"
