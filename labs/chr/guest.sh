#!/bin/sh
# /init of the guest: routes-build puts it in the guest image, and the guest
# starts nothing else. In routes mode it serves requests from the host (see
# serve). Otherwise it tries what the kernel has to support, answers on the
# serial console and turns the guest off. Each answer is one line, "KEY VALUE",
# between two marker lines. routes.sh decides what passes. If init ends early,
# the kernel panics and QEMU ends.
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev
exec </dev/null >/dev/ttyS0 2>/dev/null

links() { (cd /sys/class/net && echo *); }

# Every check creates something, sees that it is there, removes it and sees
# that it is gone. Loading a module first proves nothing, so its result is not
# used. No check sets a key, a peer or an address, or turns a link on.
check_wireguard() {
  modprobe wireguard
  ip link add leyline0 type wireguard &&
    [ "$(wg show interfaces)" = leyline0 ] &&
    ip link delete leyline0 &&
    [ "$(links)" = lo ]
}
check_tun() {
  modprobe tun
  ip tuntap add dev leyline0 mode tun &&
    [ "$(ip tuntap show | cut -d : -f 1)" = leyline0 ] &&
    ip tuntap del dev leyline0 mode tun &&
    [ "$(links)" = lo ]
}
check_netns() {
  ip netns add leyline &&
    inside=$(ip netns exec leyline readlink /proc/self/ns/net) &&
    outside=$(readlink /proc/self/ns/net) &&
    [ -n "$inside" ] && [ -n "$outside" ] && [ "$inside" != "$outside" ] &&
    ip netns delete leyline &&
    left=$(ip netns list) && [ -z "$left" ]
}
check_nftables() {
  modprobe nf_tables
  nft add table inet leyline &&
    nft add chain inet leyline input '{ type filter hook input priority filter; }' &&
    nft add rule inet leyline input counter &&
    rules=$(nft list table inet leyline) &&
    echo "$rules" | grep 'hook input' &&
    echo "$rules" | grep 'counter packets' &&
    nft delete table inet leyline &&
    left=$(nft list tables) && [ -z "$left" ]
}

# try NAME: answers "ok", or "failed" with the last commands and messages.
try() {
  if trace=$({ set -x; "check_$1"; } 2>&1); then
    echo "$1 ok"
  else
    echo "$1 failed: $(echo "$trace" | tail -n 2 | tr -c '[:print:]' ' ' | cut -c 1-200)"
  fi
}

# --- Routes mode ---------------------------------------------------------------
# With leyline.mode=serve, the guest runs requests from the host. They come on
# a virtio-serial port, never on a network. A request is one line,
# "REQ ID SECONDS SCRIPT", with the script in base64. The answer is one line,
# "REP ID EXIT-CODE OUTPUT", with at most 1 MiB of output in base64. The script
# runs as root in the guest. Its time limit ends it, but not its children.
handle() {
  set -f
  # shellcheck disable=SC2086 # the words of the request are split on purpose
  set -- $1
  set +f
  [ $# -eq 4 ] && [ "$1" = REQ ] || return 0
  case $2 in '' | *[!0-9a-f]*) return 0 ;; esac
  case $3 in '' | *[!0-9]*) return 0 ;; esac
  if echo "$4" | base64 -d >/run/request 2>/dev/null; then
    timeout "$3" sh /run/request </dev/null >/run/output 2>&1
    code=$?
  else
    echo "the request is not valid base64" >/run/output
    code=125
  fi
  printf 'REP %s %s %s\n' "$2" "$code" "$(head -c 1048576 /run/output | base64 | tr -d '\n')"
  rm -f /run/request /run/output
}

serve() {
  # Requests can hold a router's password, so only root may read them. Test
  # clients run as nobody and need a /tmp of their own.
  umask 077
  chmod 1777 /tmp
  # sshpass needs a pseudo-terminal.
  mkdir -p /dev/pts
  mount -t devpts -o mode=0620,ptmxmode=0666 devpts /dev/pts
  # IPv6 is off and nothing forwards until a later step asks for it.
  sysctl -qw net.ipv6.conf.all.disable_ipv6=1 net.ipv6.conf.default.disable_ipv6=1 net.ipv4.ip_forward=0
  modprobe virtio_console 2>/dev/null
  port=""
  for _ in $(seq 100); do
    for dir in /sys/class/virtio-ports/*; do
      [ "$(cat "$dir/name" 2>/dev/null)" != org.leyline.control ] || port=/dev/${dir##*/}
    done
    [ -z "$port" ] || [ ! -c "$port" ] || break
    sleep 0.1
  done
  if [ -z "$port" ] || [ ! -c "$port" ]; then
    echo "leyline-guest: no control port"
    poweroff -f
  fi
  echo "leyline-guest serving"
  exec 3<>"$port"
  # A read returns at once while no host program is connected, so wait. A
  # write waits until one is connected.
  while :; do
    if IFS= read -r line <&3; then handle "$line" >&3; else sleep 0.2; fi
  done
}

case " $(cat /proc/cmdline) " in *" leyline.mode=serve "*) serve ;; esac

# --- Check alone ----------------------------------------------------------------
# The empty line ends anything that the firmware or the kernel left unfinished.
echo
echo "leyline-guest begin"
echo "build $(cat /build-id)"
echo "kernel $(uname -r)"
# From the package database in the guest. There are no repositories to ask.
apk list --installed --manifest --repositories-file /dev/null | sed 's/^/package /'
# The tools of step 5, from p3-tools/: their hash, and their exit code without
# arguments, which is their usage error (2) if they run on this kernel.
for tool in /usr/local/bin/leyline-*; do
  [ -f "$tool" ] || continue
  "$tool" </dev/null >/dev/null 2>&1
  code=$?
  echo "tool ${tool##*/} $(sha256sum <"$tool" | cut -d ' ' -f 1) $code"
done
# From R12: util-linux's setpriv, and what a command run by it as uid 4100 sees,
# with CAP_NET_ADMIN alone and with no capability. The same recipe is in
# cases.sh, and the expected lines in routes.sh.
echo "setpriv $(/bin/setpriv --version 2>&1 | head -n 1)"
# shellcheck disable=SC2016 # expanded by the sh that setpriv starts
r12_status='echo $(id -u) $(id -g) $(id -G) $(awk '"'"'/^(Cap(Inh|Prm|Eff|Bnd|Amb)|NoNewPrivs):/ { print $2 }'"'"' /proc/self/status)'
echo "capped $(/bin/setpriv --reuid=4100 --regid=4100 --clear-groups --nnp --inh-caps=-all,+net_admin \
  --ambient-caps=-all,+net_admin --bounding-set=-all,+net_admin -- sh -c "$r12_status" 2>&1 | head -n 1)"
echo "uncapped $(/bin/setpriv --reuid=4100 --regid=4100 --clear-groups --nnp --inh-caps=-all \
  --ambient-caps=-all --bounding-set=-all -- sh -c "$r12_status" 2>&1 | head -n 1)"
echo "memory-kb $(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } END { print t, a }' /proc/meminfo)"
echo "disk-mounts $(grep -c '^/dev/' /proc/mounts)"
echo "links-before $(links)"
for name in wireguard tun netns nftables; do try "$name"; done
echo "links-after $(links)"
echo "leyline-guest end"
# Time for the serial port to send the last line.
sleep 1
poweroff -f
