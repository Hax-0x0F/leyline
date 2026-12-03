#!/bin/sh
# Runs a command as the unprivileged user that `ci-install.sh user` creates, in
# the current folder, with CI=true and the Rust tools on PATH:
#   scripts/ci-as-user.sh scripts/check.sh
# Linux CI containers only, and only as root. Not for a workstation.
set -eu
if [ "$#" -eq 0 ]; then
  echo "usage: scripts/ci-as-user.sh command [argument ...]" >&2
  exit 2
fi
exec runuser -u ci -- env \
  HOME=/var/lib/ci \
  CI=true \
  PATH="/var/lib/ci/.cargo/bin:$PATH" \
  "$@"
