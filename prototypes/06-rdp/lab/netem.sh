#!/bin/sh
# The link profiles of prototype 6 (docs/prototypes/6-to-11.md, "Bad
# links") on the KVM host: netem on the RD Gateway VM's macvtap device,
# for the client's traffic only, in both directions. Needs root; run it
# with sudo, never in herdr.
#
#   sudo ./netem.sh apply none|poor|bad|minimum --client ADDR
#   sudo ./netem.sh outage --client ADDR     # none for 30 s, then bad
#   sudo ./netem.sh schedule --client ADDR   # every profile in turn (below)
#   sudo ./netem.sh clear
#   sudo ./netem.sh status
#
# Towards the VM (the device's egress), TCP packets from ADDR to port 443
# go through netem. From the VM (the device's ingress), TCP packets from
# port 443 to ADDR are redirected to an ifb device, which has its own netem.
# Every other packet passes unchanged, so SSH to the VM, which live_all.py
# uses to read the gateway's logs, keeps the lab's own link. Each direction gets the profile's rate and loss, and
# half its round trip and jitter, so a round trip adds up to the profile's.
# The queue holds about half a second at the profile's rate, so a flood
# shows as loss rather than as minutes of delay.
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin
DOMAIN=leyline-rdgw
IFB=ifb-leyline

usage() {
  echo "usage: $0 apply none|poor|bad|minimum --client ADDR | outage --client ADDR | schedule --client ADDR | clear | status" >&2
  exit 2
}

[ "$(id -u)" = 0 ] || { echo "run it with sudo" >&2; exit 2; }

# The VM's macvtap device, from libvirt; never from an argument.
dev() {
  d=$(virsh -c qemu:///system domiflist "$DOMAIN" | awk '$2 == "direct" { print $1; exit }')
  case "$d" in
  macvtap[0-9]*) echo "$d" ;;
  *) echo "no macvtap device for $DOMAIN (is it running?)" >&2; exit 1 ;;
  esac
}

client() {
  [ "${1:-}" = --client ] || usage
  # Four numbers from 0 to 255: the address goes into tc filters.
  echo "$2" | awk -F. 'NF == 4 { for (i = 1; i <= 4; i++) if ($i !~ /^[0-9]+$/ || $i > 255) exit 1; ok = 1 }
    END { exit !ok }' || { echo "--client needs an IPv4 address" >&2; exit 2; }
  echo "$2"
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

clear_all() {
  d=$(dev)
  tc qdisc del dev "$d" root 2>/dev/null || true
  tc qdisc del dev "$d" ingress 2>/dev/null || true
  ip link del "$IFB" 2>/dev/null || true
}

apply() { # profile client
  clear_all
  [ "$1" = none ] && { say "profile none (no shaping)"; return 0; }
  d=$(dev)
  # shellcheck disable=SC2046 # five separate words
  set -- "$1" "$2" $(params "$1")
  profile=$1 addr=$2 rate=$3 delay=$4 jitter=$5 loss=$6 limit=$7
  netem="netem delay $delay $jitter loss $loss rate $rate limit $limit"
  [ "$profile" = blackhole ] && netem="netem loss 100% limit $limit"
  # Towards the VM: packets from the client.
  tc qdisc add dev "$d" root handle 1: prio
  # shellcheck disable=SC2086 # $netem is a list of tc words
  tc qdisc add dev "$d" parent 1:1 handle 10: $netem
  tc filter add dev "$d" parent 1: protocol ip prio 1 u32 match ip src "$addr/32" \
    match ip protocol 6 0xff match ip dport 443 0xffff flowid 1:1
  # Everything else to band 2, unchanged.
  tc filter add dev "$d" parent 1: protocol all prio 2 matchall flowid 1:2
  # From the VM: packets to the client, through the ifb device.
  modprobe ifb numifbs=0
  ip link add "$IFB" type ifb
  ip link set "$IFB" up
  # shellcheck disable=SC2086
  tc qdisc add dev "$IFB" root $netem
  tc qdisc add dev "$d" handle ffff: ingress
  tc filter add dev "$d" parent ffff: protocol ip u32 match ip dst "$addr/32" \
    match ip protocol 6 0xff match ip sport 443 0xffff action mirred egress redirect dev "$IFB"
  say "profile $profile on $d for $addr, TCP 443: $rate, one way $delay +- $jitter, loss $loss"
}

say() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $*"; }

status() {
  d=$(dev)
  echo "== $d"; tc -s qdisc show dev "$d"; tc filter show dev "$d"; tc filter show dev "$d" parent ffff: 2>/dev/null || true
  if ip link show "$IFB" >/dev/null 2>&1; then echo "== $IFB"; tc -s qdisc show dev "$IFB"; fi
}

outage() { # client
  apply blackhole "$1"
  say "outage: nothing passes for 30 s"
  sleep 30
  apply bad "$1"
}

# Every profile in turn. live_all.py --profiles schedule follows it by the
# round trip that it measures to the gateway, so no clock is shared. The
# Minimum step holds the 15-minute session of the pass criteria.
schedule() { # client
  trap 'clear_all; say "stopped; shaping removed"; exit 1' INT TERM
  apply none "$1"; sleep "${STEP_NONE:-600}"
  apply poor "$1"; sleep "${STEP_POOR:-1200}"
  apply bad "$1"; sleep "${STEP_BAD:-1500}"
  apply minimum "$1"; sleep "${STEP_MINIMUM:-2700}"
  apply none "$1"; sleep "${STEP_GAP:-120}"
  outage "$1"; sleep "${STEP_AFTER_OUTAGE:-300}"
  clear_all
  say "schedule done; shaping removed"
}

case "${1:-}" in
apply) [ $# -eq 4 ] || usage; apply "$2" "$(client "$3" "$4")" ;;
outage) [ $# -eq 3 ] || usage; outage "$(client "$2" "$3")" ;;
schedule) [ $# -eq 3 ] || usage; schedule "$(client "$2" "$3")" ;;
clear) clear_all; say "shaping removed" ;;
status) status ;;
*) usage ;;
esac
