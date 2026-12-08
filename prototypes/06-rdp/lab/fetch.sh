#!/bin/sh
# Resumable, re-runnable downloads for the RD Gateway lab, into $LAB_DIR/iso.
# Run it detached on the KVM host: setsid nohup ./fetch.sh >> fetch.log 2>&1 < /dev/null &
# A file is done when its size equals the server's Content-Length.
LAB_DIR=${LAB_DIR:-$HOME/leyline-lab}
mkdir -p "$LAB_DIR/iso" && cd "$LAB_DIR/iso" || exit 1
WS_URL="https://go.microsoft.com/fwlink/?linkid=2345730&clcid=0x409&culture=en-us&country=us"
VW_BASE="https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/archive-virtio/virtio-win-0.1.302-1"

remote_size() {
  curl -fsIL "$1" | tr -d '\r' | awk 'tolower($1)=="content-length:"{n=$2} END{print n}'
}

fetch() { # url file
  want=$(remote_size "$1")
  tries=0
  while :; do
    have=$(stat -c %s "$2" 2>/dev/null || echo 0)
    if [ -n "$want" ] && [ "$have" = "$want" ]; then echo "done $2 $have"; return 0; fi
    tries=$((tries + 1))
    if [ "$tries" -gt 30 ]; then echo "giving up on $2 at $have of $want"; return 1; fi
    curl -fL -C - --retry 5 --retry-delay 10 -sS -o "$2" "$1" || sleep 15
  done
}

date -u +%FT%TZ >> started.txt
[ -s virtio-win.CHECKSUM ] || curl -fsSL -o virtio-win.CHECKSUM "$VW_BASE/CHECKSUM"
fetch "$VW_BASE/virtio-win-0.1.302.iso" virtio-win-0.1.302.iso || exit 1
fetch "$WS_URL" ws2025-eval-en-us.iso || exit 1
sha256sum virtio-win-0.1.302.iso ws2025-eval-en-us.iso > SHA256SUMS.local
date -u +%FT%TZ > finished.txt
