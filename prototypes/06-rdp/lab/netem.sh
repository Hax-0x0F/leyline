#!/bin/sh
# The link profiles of prototype 6 (docs/prototypes/6-to-11.md, "Bad
# links") on the KVM host: netem on the lower device of the RD Gateway VM's
# macvtap (the host's NIC), for the client's traffic to and from the VM's
# port 443 only, in both directions. Needs root; run it with sudo, never in
# herdr.
#
#   sudo ./netem.sh apply none|poor|bad|minimum --client ADDR --vm ADDR [--dev DEV]
#   sudo ./netem.sh outage --client ADDR --vm ADDR [--dev DEV]    # none for 30 s, then bad
#   sudo ./netem.sh schedule --client ADDR --vm ADDR [--dev DEV]  # every profile in turn (below)
#   sudo ./netem.sh clear [--dev DEV]
#   sudo ./netem.sh status [--dev DEV]
#
# Why the lower device: with macvtap, frames from the NIC to the guest go
# through macvtap's rx handler straight into the tap queue, and the guest's
# frames leave through the lower device; neither passes the macvtap
# device's own qdiscs. On 2026-12-09 netem on macvtap3 saw 0 of 559 packets
# (fourth-slice.md). tc ingress on the lower device runs before the macvtap
# rx handler, and the lower device's egress carries the guest's frames.
#
# From the VM (the lower device's egress): TCP from VM:443 to the client
# goes through netem. Towards the VM (the lower device's ingress): TCP from
# the client to VM:443 is redirected to an ifb device with its own netem.
# Both filters name both addresses, so nothing else on the host is shaped:
# SSH to the VM, which live_all.py uses to read the gateway's logs, keeps
# the lab's own link. Each direction gets the profile's rate and loss, and
# half its round trip and jitter, so a round trip adds up to the profile's.
# The queue holds about half a second at the profile's rate, so a flood
# shows as loss rather than as minutes of delay.
#
# The lower device is the host's NIC: apply replaces its root qdisc with a
# prio whose other band passes everything unchanged, and clear deletes it,
# which gives the device its default qdisc back. apply refuses to run when
# the device has an ingress qdisc that this script did not add.
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin
DOMAIN=leyline-rdgw
IFB=ifb-leyline

usage() {
  echo "usage: $0 apply none|poor|bad|minimum --client ADDR --vm ADDR [--dev DEV]" >&2
  echo "       $0 outage|schedule --client ADDR --vm ADDR [--dev DEV]" >&2
  echo "       $0 clear|status [--dev DEV]" >&2
  exit 2
}

[ "$(id -u)" = 0 ] || { echo "run it with sudo" >&2; exit 2; }

# Four numbers from 0 to 255: the address goes into tc filters.
ipv4() { # name value
  echo "$2" | awk -F. 'NF == 4 { for (i = 1; i <= 4; i++) if ($i !~ /^[0-9]+$/ || $i > 255) exit 1; ok = 1 }
    END { exit !ok }' || { echo "$1 needs an IPv4 address" >&2; exit 2; }
  echo "$2"
}

# The VM's macvtap device, from libvirt; never from an argument.
macvtap() {
  d=$(virsh -c qemu:///system domiflist "$DOMAIN" | awk '$2 == "direct" { print $1; exit }')
  case "$d" in
  macvtap[0-9]*) echo "$d" ;;
  *) echo "no macvtap device for $DOMAIN (is it running?)" >&2; exit 1 ;;
  esac
}

# The device to shape: --dev, or the macvtap's lower device ("macvtap3@enp8s0").
lower() { # [dev]
  if [ -n "${1:-}" ]; then
    d=$1
  else
    m=$(macvtap)
    d=$(ip -o link show dev "$m" | sed -n 's/^[0-9]*: [^@:]*@\([^:]*\):.*/\1/p')
  fi
  case "$d" in
  "" | *[!A-Za-z0-9_.-]*) echo "no lower device found; give it with --dev" >&2; exit 1 ;;
  esac
  ip link show dev "$d" >/dev/null 2>&1 || { echo "no device $d" >&2; exit 1; }
  echo "$d"
}

# rate, one-way delay, one-way jitter, loss per direction, queue in packets
params() {
  case "$1" in
  poor) echo "1mbit 75ms 10ms 1% 60" ;;
  bad) echo "256kbit 200ms 25ms 3% 30" ;;
  minimum) echo "64kbit 400ms 50ms 5% 20" ;;
  blackhole) echo "1mbit 0ms 0ms 100% 10" ;;
  *) usage ;;
  esac
}

say() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $*"; }

# Removes only what this script adds: its root prio (handle 1:), its
# ingress qdisc and its ifb device.
clear_all() { # dev
  if tc qdisc show dev "$1" root | grep -q '^qdisc prio 1: '; then
    tc qdisc del dev "$1" root
  fi
  if ip link show "$IFB" >/dev/null 2>&1; then
    tc qdisc del dev "$1" ingress 2>/dev/null || true
    ip link del "$IFB"
  fi
}

apply() { # profile client vm dev
  clear_all "$4"
  [ "$1" = none ] && { say "profile none (no shaping)"; return 0; }
  if tc qdisc show dev "$4" ingress | grep -q ingress; then
    echo "$4 has an ingress qdisc that this script did not add; not touching it" >&2
    exit 1
  fi
  # shellcheck disable=SC2046 # five separate words
  set -- "$1" "$2" "$3" "$4" $(params "$1")
  profile=$1 client=$2 vm=$3 d=$4 rate=$5 delay=$6 jitter=$7 loss=$8 limit=$9
  netem="netem delay $delay $jitter loss $loss rate $rate limit $limit"
  [ "$profile" = blackhole ] && netem="netem loss 100% limit $limit"
  # From the VM: its packets leave through the lower device.
  tc qdisc add dev "$d" root handle 1: prio
  # shellcheck disable=SC2086 # $netem is a list of tc words
  tc qdisc add dev "$d" parent 1:1 handle 10: $netem
  tc filter add dev "$d" parent 1: protocol ip prio 1 u32 match ip src "$vm/32" match ip dst "$client/32" \
    match ip protocol 6 0xff match ip sport 443 0xffff flowid 1:1
  # Everything else to band 2, unchanged.
  tc filter add dev "$d" parent 1: protocol all prio 2 matchall flowid 1:2
  # Towards the VM: tc ingress runs before macvtap's rx handler.
  modprobe ifb numifbs=0
  ip link add "$IFB" type ifb
  ip link set "$IFB" up
  # shellcheck disable=SC2086
  tc qdisc add dev "$IFB" root $netem
  tc qdisc add dev "$d" handle ffff: ingress
  tc filter add dev "$d" parent ffff: protocol ip u32 match ip src "$client/32" match ip dst "$vm/32" \
    match ip protocol 6 0xff match ip dport 443 0xffff action mirred egress redirect dev "$IFB"
  say "profile $profile on $d between $client and $vm:443: $rate, one way $delay +- $jitter, loss $loss"
}

status() { # dev
  echo "== $1"
  tc -s qdisc show dev "$1"
  tc -s filter show dev "$1"
  tc -s filter show dev "$1" parent ffff: 2>/dev/null || true
  if ip link show "$IFB" >/dev/null 2>&1; then echo "== $IFB"; tc -s qdisc show dev "$IFB"; fi
}

outage() { # client vm dev
  apply blackhole "$1" "$2" "$3"
  say "outage: nothing passes for 30 s"
  sleep 30
  apply bad "$1" "$2" "$3"
}

# Every profile in turn. live_all.py --profiles schedule follows it by the
# round trip that it measures to the gateway, so no clock is shared. The
# Minimum step holds the 15-minute session of the pass criteria.
schedule() { # client vm dev
  # The trap runs outside this function, so it reads a global.
  sched_dev=$3
  trap 'clear_all "$sched_dev"; say "stopped; shaping removed"; exit 1' INT TERM
  apply none "$@"; sleep "${STEP_NONE:-600}"
  apply poor "$@"; sleep "${STEP_POOR:-1200}"
  apply bad "$@"; sleep "${STEP_BAD:-1500}"
  apply minimum "$@"; sleep "${STEP_MINIMUM:-2700}"
  apply none "$@"; sleep "${STEP_GAP:-120}"
  outage "$@"; sleep "${STEP_AFTER_OUTAGE:-300}"
  clear_all "$3"
  say "schedule done; shaping removed"
}

# The command, an optional profile, then options in any order.
cmd=${1:-}
[ $# -gt 0 ] && shift
profile=
if [ "$cmd" = apply ]; then profile=${1:-}; [ $# -gt 0 ] && shift; fi
client='' vm='' devarg=''
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case "$1" in
  --client) client=$(ipv4 --client "$2") ;;
  --vm) vm=$(ipv4 --vm "$2") ;;
  --dev) devarg=$2 ;;
  *) usage ;;
  esac
  shift 2
done
case "$cmd" in
apply | outage | schedule) [ -n "$client" ] && [ -n "$vm" ] || usage ;;
clear | status) [ -z "$client$vm" ] || usage ;;
*) usage ;;
esac
dev=$(lower "$devarg")
case "$cmd" in
apply)
  case "$profile" in none | poor | bad | minimum) ;; *) usage ;; esac
  apply "$profile" "$client" "$vm" "$dev"
  ;;
outage) outage "$client" "$vm" "$dev" ;;
schedule) schedule "$client" "$vm" "$dev" ;;
clear) clear_all "$dev"; say "shaping removed from $dev" ;;
status) status "$dev" ;;
esac
