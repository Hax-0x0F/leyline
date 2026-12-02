#!/usr/bin/env bash
# Tests of interrupted commands and refusals in routes mode (prototype 3,
# step 2). Runs where lab.sh runs, and uses only lab.sh. It needs a lab that is
# stopped and has a current guest image. It interrupts routes-build, so it
# downloads the guest's packages again for each build: about 80 MB each.
# Usage: faults.sh start|build [INT|TERM|KILL|ssh...] or faults.sh refusals
set -u

dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

lab() { "$dir/lab.sh" "$@"; }
say() { printf '%s\n' "$*"; }
pass() { say "PASS: $*"; }
fail() {
  say "FAIL: $*"
  failed=$((failed + 1))
}
quiet() { "$@" >/dev/null; }
check() { # DESCRIPTION COMMAND...
  local what=$1
  shift
  if "$@"; then pass "$what"; else fail "$what"; fi
}

# The containers and the images with the lab's id, as status prints them.
containers() { lab status | awk '/^containers:/ { c = 1; next } /^images:/ { c = 0 } c'; }
images() { lab status | awk '/^images:/ { i = 1; next } i'; }

wait_for() { # FILE TEXT SECONDS
  local end=$((SECONDS + $3))
  while [ "$SECONDS" -lt "$end" ]; do
    if grep -F -e "$2" "$1" >/dev/null 2>&1; then return 0; fi
    sleep 0.2
  done
  return 1
}

# After a fault: down may refuse while the interrupted command still runs.
# Then no container may be left, the images must be the expected ones, and
# the host's network hashes must match. Another program may change the host,
# so a different hash is inconclusive, not a failure of the lab.
# With a third argument, a guest image is also accepted: a command whose SSH
# connection drops keeps running on the host, and can finish the build.
settle() { # WHAT EXPECTED-IMAGES [guest-image-allowed]
  local i hashes seen
  say "after $1, status shows:"
  lab status | sed -n '/^containers:/,$p' | sed 's/^/    /'
  for i in $(seq 60); do
    if lab down >/dev/null 2>&1; then break; fi
    [ "$i" -lt 60 ] || fail "after $1, down did not succeed within 2 minutes"
    sleep 2
  done
  check "after $1, down leaves no container" [ -z "$(containers)" ]
  seen=$(images)
  [ -z "${3:-}" ] || seen=$(grep -v '^  localhost/leyline-lab-routes:1 ' <<<"$seen")
  check "after $1, the lab's images are as expected, with no untagged image" [ "$seen" = "$2" ]
  hashes=$(lab host-hashes)
  if [ "$hashes" = "$baseline" ]; then
    pass "after $1, the host's network hashes match"
  else
    say "INCONCLUSIVE: after $1, these host network hashes changed: $(diff <(echo "$baseline") <(echo "$hashes") | sed -n 's/^> \([a-z0-9]*\) .*/\1/p' | tr '\n' ' ')"
  fi
}

# interrupt COMMAND MARK DELAY FAULT: starts COMMAND, waits for MARK in its
# output and DELAY seconds more, then applies FAULT: a signal to the command
# on the host, or "ssh", which kills the local SSH client.
interrupt() {
  local log=$work/log job code
  # Not through lab(): $! must be lab.sh itself, the parent of its SSH client.
  "$dir/lab.sh" "$1" >"$log" 2>&1 &
  job=$!
  if ! wait_for "$log" "$2" 120; then
    fail "$1 never printed '$2'"
    wait "$job"
    return
  fi
  sleep "$3"
  case $4 in
    ssh) pkill -KILL -P "$job" -x ssh || say "NOT TESTED: no SSH client to stop" ;;
    *) lab fault-signal "$4" "$1" >/dev/null || say "NOT TESTED: $1 had already ended before SIG$4" ;;
  esac
  wait "$job"
  code=$?
  say "$1, interrupted by $4 $3 s after '$2', ended with exit code $code. Its last lines:"
  tail -n 2 "$log" | sed 's/^/    /'
}

# says COMMAND TEXT: the command must succeed and say TEXT.
says() {
  local output
  output=$(lab "$1" 2>&1) || return 1
  [[ $output == *"$2"* ]]
}

# refused COMMAND TEXT: the command must fail and say TEXT.
refused() {
  local output
  output=$(lab "$1" 2>&1) && return 1
  [[ $output == *"$2"* ]]
}

baseline=$(lab host-hashes) || exit 1
[ -z "$(containers)" ] || {
  say "the lab must be stopped first"
  exit 1
}

faults=("${@:2}")
[ ${#faults[@]} -gt 0 ] || faults=(INT TERM KILL ssh)
for fault in "${faults[@]}"; do
  case $fault in INT | TERM | KILL | ssh) ;; *) exit 2 ;; esac
done

case ${1:-} in
  build)
    lab routes-remove || exit 1
    expected=$(images)
    for fault in "${faults[@]}"; do
      interrupt routes-build "building localhost/leyline-lab-routes:1" 4 "$fault"
      settle "routes-build with $fault" "$expected" "$([ "$fault" != ssh ] || echo allowed)"
    done
    check "routes-build then succeeds" quiet lab routes-build
    ;;
  start)
    expected=$(images)
    # The guest answers about 1 s after it starts, so the fault comes at once:
    # before the namespace owner starts, and while the guest boots.
    for mark in "routes-up: lab" "starting the guest"; do
      for fault in "${faults[@]}"; do
        interrupt routes-up "$mark" 0 "$fault"
        settle "routes-up with $fault after '$mark'" "$expected"
      done
    done
    check "routes-up succeeds" lab routes-up
    check "the guest's QEMU is stopped by SIGKILL" lab fault-kill-guest
    check "routes-test refuses afterwards" refused routes-test "routes mode is not running"
    check "routes-trap-test refuses afterwards" refused routes-trap-test "routes mode is not running"
    check "routes-cases refuses afterwards" refused routes-cases "routes mode is not running"
    check "routes-idle-cases refuses afterwards" refused routes-idle-cases "routes mode is not running"
    settle "SIGKILL of QEMU" "$expected"
    ;;
  refusals)
    check "routes-up succeeds (control)" lab routes-up
    before=$(containers)
    for command in up test reset routes-check routes-build routes-remove; do
      check "with routes mode running, $command refuses" refused "$command" "routes mode may still be running"
    done
    check "routes mode's containers are unchanged" [ "$(containers)" = "$before" ]
    check "routes-up says that routes mode is already running (control)" says routes-up "already running"
    check "down succeeds" quiet lab down
    check "up starts the routers (control)" lab up
    for command in routes-up routes-reset routes-test routes-trap-test routes-cases routes-idle-cases routes-build routes-check; do
      check "with the routers running, $command refuses" refused "$command" "lab-a may still be there"
    done
    check "down succeeds" quiet lab down
    check "no container is left" [ -z "$(containers)" ]
    ;;
  *)
    say "usage: faults.sh start|build [INT|TERM|KILL|ssh...] or faults.sh refusals"
    exit 2
    ;;
esac
say "$failed check(s) failed"
[ "$failed" -eq 0 ]
