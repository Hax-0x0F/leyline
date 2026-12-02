#!/bin/sh
# Entry point of the CHR lab. See README.md.
# With LEYLINE_LAB_SSH=user@host the lab runs on that host, otherwise on this one.
set -eu

usage() {
  echo "usage: lab.sh preflight|up|status|test|reset|down|destroy [--yes]" >&2
  echo "       lab.sh routes-build|routes-check|routes-remove|routes-up|routes-test|routes-reset" >&2
  echo "       lab.sh host-hashes|fault-kill-guest|fault-signal INT|TERM|KILL routes-up|routes-build" >&2
  exit 2
}

[ $# -ge 1 ] || usage
case "$1" in
  preflight | up | status | test | reset | down | routes-build | routes-check | routes-remove | routes-up | routes-test | routes-reset | host-hashes | fault-kill-guest) [ $# -eq 1 ] || usage ;;
  fault-signal)
    [ $# -eq 3 ] || usage
    case "$2" in INT | TERM | KILL) ;; *) usage ;; esac
    case "$3" in routes-up | routes-build) ;; *) usage ;; esac
    ;;
  destroy) [ $# -eq 1 ] || { [ $# -eq 2 ] && [ "$2" = --yes ]; } || usage ;;
  *) usage ;;
esac

dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

# The host gets the program on stdin, so nothing has to be copied to it.
program() {
  cat "$dir/host.sh" "$dir/routes.sh" "$dir/routes-mode.sh" "$dir/tests.sh"
  # guest.sh runs in the guest, so the host gets it as text.
  echo "GUEST_INIT=\$(cat <<'END_OF_GUEST'"
  cat "$dir/guest.sh"
  printf '%s\n' END_OF_GUEST ')'
  echo 'main "$@"; exit'
}

# Without keepalives, a dropped connection can leave the client waiting for
# ever, while the command on the host has already ended.
if [ -n "${LEYLINE_LAB_SSH:-}" ]; then
  case "$LEYLINE_LAB_SSH" in -* | *[!A-Za-z0-9@._:-]*) echo "LEYLINE_LAB_SSH is not a valid target" >&2; exit 2 ;; esac
  # The arguments were checked above, so they are safe in the remote command.
  program | ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o ForwardAgent=no \
    -o ServerAliveInterval=15 -o ServerAliveCountMax=4 \
    -o ConnectTimeout=8 -o ControlMaster=no -o ControlPath=none \
    "$LEYLINE_LAB_SSH" "bash -s -- $*"
else
  program | bash -s -- "$@"
fi
