#!/bin/sh
# A synthetic "server" that writes a generated file to the PTY, for the
# speed test in the app. Never a real host.
#   flood.sh <file>
set -eu
cat "$1"
printf '\r\nflood done\r\n'
