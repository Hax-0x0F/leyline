#!/bin/sh
# /init of the guest: routes-build puts it in the guest image, and the guest
# starts nothing else. It tries what the kernel has to support, answers on the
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

# The empty line ends anything that the firmware or the kernel left unfinished.
echo
echo "leyline-guest begin"
echo "build $(cat /build-id)"
echo "kernel $(uname -r)"
# From the package database in the guest. There are no repositories to ask.
apk list --installed --manifest --repositories-file /dev/null | sed 's/^/package /'
echo "memory-kb $(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } END { print t, a }' /proc/meminfo)"
echo "disk-mounts $(grep -c '^/dev/' /proc/mounts)"
echo "links-before $(links)"
for name in wireguard tun netns nftables; do try "$name"; done
echo "links-after $(links)"
echo "leyline-guest end"
# Time for the serial port to send the last line.
sleep 1
poweroff -f
