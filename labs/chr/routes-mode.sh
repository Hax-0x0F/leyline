# shellcheck shell=bash
# Routes mode of prototype 3: the guest, and later both routers, in one Podman
# namespace that has only loopback. Uses the functions in host.sh, routes.sh
# and tests.sh. Step 2 starts the guest without links.

# --- The guest's control channel ---------------------------------------------

# guest_run SECONDS: runs the shell script on stdin as root in the guest and
# prints its output. Returns its exit code, or 124 if no answer came in time.
# The request and the answer pass through a virtio-serial port, never a network.
guest_run() {
  local seconds=$1 id request reply="" line out in pid code sent=no
  id=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
  request="REQ $id $seconds $(base64 -w 0)"
  coproc CONTROL { command podman exec -i "$ROUTES_GUEST" socat - UNIX-CONNECT:/run/lab/control.sock,shut-none 2>/dev/null 9<&-; }
  out=${CONTROL[0]} in=${CONTROL[1]} pid=$CONTROL_PID
  # If socat has already ended, the write fails instead of stopping the
  # script. A subshell would not do: it cannot use the coprocess's descriptors.
  trap '' PIPE
  if { printf '%s\n' "$request" >&"$in"; } 2>/dev/null; then sent=yes; fi
  trap 'exit 141' PIPE
  # A late answer to an earlier request has another id, and is skipped.
  while [ "$sent" = yes ] && IFS= read -r -t $((seconds + 10)) -u "$out" line; do
    if [[ $line == "REP $id "* ]]; then
      reply=$line
      break
    fi
  done
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  [ -n "$reply" ] || return 124
  read -r _ _ code line <<<"$reply"
  [ -z "$line" ] || base64 -d <<<"$line"
  return "$code"
}

# --- Start and stop -----------------------------------------------------------

# The namespace owner has only loopback and does nothing else.
start_routes_net() {
  pod run -d --name "$ROUTES_NET" --label "$LABEL=$ID" --pull=never --restart no --network none \
    --sysctl net.ipv6.conf.all.disable_ipv6=1 --sysctl net.ipv6.conf.default.disable_ipv6=1 \
    --cap-drop all --security-opt no-new-privileges --read-only \
    --memory 64m --memory-swap 64m --pids-limit 16 --log-driver none \
    "$ROUTES_IMAGE" sleep infinity >/dev/null
}

# start_guest [QEMU-ARG...]: the guest in the shared namespace. Its console
# goes to the container's log, and requests to its control port.
start_guest() {
  local begin=$SECONDS
  pod run -d --name "$ROUTES_GUEST" --label "$LABEL=$ID" --pull=never --restart no \
    --network "container:$ROUTES_NET" --device /dev/kvm \
    --cap-drop all --security-opt no-new-privileges --read-only \
    --tmpfs /run/lab:rw,size=1m,mode=0700 \
    --cpus 1 --memory 960m --memory-swap 960m --pids-limit 64 \
    --log-driver k8s-file --log-opt max-size=1mb "$ROUTES_IMAGE" \
    qemu-system-x86_64 -nodefaults -no-user-config -display none -no-reboot \
    -machine q35,accel=kvm -cpu host -smp 1 -m 768 \
    -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
    -kernel /guest/vmlinuz -initrd /guest/initramfs \
    -append "console=ttyS0 loglevel=1 panic=-1 leyline.mode=serve" -serial stdio \
    -device virtio-serial-pci \
    -chardev socket,id=control,path=/run/lab/control.sock,server=on,wait=off \
    -device virtserialport,chardev=control,name=org.leyline.control \
    -qmp unix:/run/lab/qmp.sock,server=on,wait=off "$@" >/dev/null
  while [ $((SECONDS - begin)) -lt 60 ]; do
    running "$ROUTES_GUEST" || die "the guest stopped: $(pod logs "$ROUTES_GUEST" 2>&1 | LC_ALL=C tr -cd '[:print:]\n' | tail -n 3)"
    if [ "$(echo 'echo ready' | guest_run 5 2>/dev/null)" = ready ]; then
      say "the guest answers after $((SECONDS - begin)) s"
      return 0
    fi
    sleep 1
  done
  die "the guest does not answer"
}

# --- The guest's network ------------------------------------------------------

# Each router has a point-to-point link to the guest: UDP on 127.0.0.1 in the
# shared namespace. Each pair of ports belongs to one link only.
link_ports() { if [ "$1" = a ]; then echo "7101 7102"; else echo "7201 7202"; fi; } # SITE: router, guest
guest_mac() { if [ "$1" = a ]; then echo 00:00:5e:00:53:1a; else echo 00:00:5e:00:53:1b; fi; }
routes_router() { echo "leyline-lab-routes-$1"; }
dgram() { echo "dgram,id=$1,local.type=inet,local.host=127.0.0.1,local.port=$2,remote.type=inet,remote.host=127.0.0.1,remote.port=$3"; }

# Namespaces in the guest. A site is a bridge with the link to its router.
# Gateways and markers are attached to it. pc has only lo until the tunnels.
GUEST_NAMESPACES="gw-a1 gw-a2 gw-b1 mark-a mark-b pc site-a site-b"
# The namespace that holds the WireGuard sockets, from step 4.
TUNNEL_NAMESPACES="$GUEST_NAMESPACES transit"
ns_address() {
  case $1 in
    gw-a1) echo 192.0.2.11 ;;
    gw-a2) echo 192.0.2.12 ;;
    gw-b1) echo 192.0.2.21 ;;
    mark-a | mark-b) echo 192.0.2.50 ;;
  esac
}
# 192.0.2.50 is used in both sites, so the markers tell them apart.
MARK_ADDRESS=192.0.2.50

# Runs as root in the guest, once after it starts. Every namespace gets IPv6
# off and forwarding off before it gets a link: a new namespace does not
# inherit them. The markers answer HTTP on port 8080 as nobody.
GUEST_NETWORK=$(
  cat <<'END'
set -eu
# Nothing loads modules by itself in the guest, not even for its network cards.
modprobe -a virtio_net bridge veth
nic() {
  local tries dir
  for tries in $(seq 50); do
    for dir in /sys/class/net/*; do
      if [ "$(cat "$dir/address")" = "$1" ]; then
        echo "${dir##*/}"
        return 0
      fi
    done
    sleep 0.1
  done
  echo "no network card with $1" >&2
  return 1
}
for ns in $NAMESPACES; do
  ip netns add "$ns"
  ip netns exec "$ns" sysctl -qw net.ipv6.conf.all.disable_ipv6=1 net.ipv6.conf.default.disable_ipv6=1 net.ipv4.ip_forward=0
  ip -n "$ns" link set lo up
done
for site in a b; do
  eval "mac=\$MAC_$site"
  dev=$(nic "$mac")
  ip link set "$dev" netns "site-$site"
  ip -n "site-$site" link set "$dev" name uplink
  ip -n "site-$site" link add br0 type bridge
  ip -n "site-$site" link set uplink master br0 up
  ip -n "site-$site" link set br0 up
done
port() { # SITE NAMESPACE ADDRESS
  ip -n "site-$1" link add "p-$2" type veth peer name eth0 netns "$2"
  ip -n "site-$1" link set "p-$2" master br0 up
  ip -n "$2" address add "$3/24" dev eth0
  ip -n "$2" link set eth0 up
}
port a gw-a1 192.0.2.11
port a gw-a2 192.0.2.12
port a mark-a "$MARK_ADDRESS"
port b gw-b1 192.0.2.21
port b mark-b "$MARK_ADDRESS"
printf 'mark-a %s\nmark-b %s\n' "$MARK_A" "$MARK_B" >/run/leyline-marks
for site in a b; do
  if [ "$site" = a ]; then mark=$MARK_A; else mark=$MARK_B; fi
  # The marker has only letters, digits and dashes.
  ip netns exec "mark-$site" busybox setpriv --nnp su -s /bin/sh nobody -c "
    while :; do
      printf 'HTTP/1.0 200 OK\r\nContent-Length: ${#mark}\r\n\r\n%s' $mark | nc -l -p 8080 >/dev/null 2>&1
    done" </dev/null >/dev/null 2>&1 &
done
echo "network ready"
END
)

# --- Tunnels (step 4) -----------------------------------------------------------

# Tunnel addresses come from 203.0.113.0/24. pc has one interface per site;
# wg-a has peers gw-a1 and gw-a2, and wg-b has peer gw-b1. The site's range is
# an allowed address of one peer only. Every WireGuard interface is created in
# transit and then moved, so its UDP socket stays on transit's loopback.
# Keepalive is off.
tunnel_address() {
  case $1 in
    pc-wg-a) echo 203.0.113.1 ;;
    pc-wg-b) echo 203.0.113.9 ;;
    gw-a1) echo 203.0.113.2 ;;
    gw-a2) echo 203.0.113.3 ;;
    gw-b1) echo 203.0.113.10 ;;
  esac
}
gateway_site() { if [ "$1" = gw-b1 ]; then echo b; else echo a; fi; }

# The firewall of each gateway: only packets from its tunnel to 192.0.2.1, and
# the replies, are forwarded, with the gateway's own address as the source.
# The first rule only counts the packets from the tunnel to the router.
GATEWAY_FIREWALL=$(
  cat <<'END'
table ip leyline {
	chain forward {
		type filter hook forward priority filter; policy drop;
		iifname "wg0" oifname "eth0" ip daddr 192.0.2.1 counter packets 0 bytes 0
		iifname "wg0" oifname "eth0" ip daddr 192.0.2.1 ct state new accept
		iifname "wg0" oifname "eth0" ip daddr 192.0.2.1 ct state established accept
		iifname "eth0" oifname "wg0" ct state established accept
	}

	chain postrouting {
		type nat hook postrouting priority srcnat; policy accept;
		oifname "eth0" masquerade
	}
}
END
)

# Runs as root in the guest after the network. Private keys stay in
# /run/wg, readable only by root, and are never printed.
GUEST_TUNNELS=$(
  cat <<'END'
set -eu
mkdir -p /run/wg
ip netns add transit
ip netns exec transit sysctl -qw net.ipv6.conf.all.disable_ipv6=1 net.ipv6.conf.default.disable_ipv6=1 net.ipv4.ip_forward=0
ip -n transit link set lo up
make() { # INTERFACE NAMESPACE ADDRESS PORT
  wg genkey >"/run/wg/$2-$1.key"
  ip -n transit link add "$1" type wireguard
  ip -n transit link set "$1" netns "$2"
  ip netns exec "$2" wg set "$1" listen-port "$4" private-key "/run/wg/$2-$1.key"
  ip -n "$2" address add "$3/32" dev "$1"
  ip -n "$2" link set "$1" up
}
public() { wg pubkey <"/run/wg/$1.key"; }
peer() { # NAMESPACE INTERFACE KEY PORT ALLOWED-IPS
  ip netns exec "$1" wg set "$2" peer "$(public "$3")" endpoint "127.0.0.1:$4" allowed-ips "$5"
}
make wg-a pc 203.0.113.1 51801
make wg-b pc 203.0.113.9 51802
make wg0 gw-a1 203.0.113.2 51811
make wg0 gw-a2 203.0.113.3 51812
make wg0 gw-b1 203.0.113.10 51821
peer pc wg-a gw-a1-wg0 51811 203.0.113.2/32,192.0.2.0/24
peer pc wg-a gw-a2-wg0 51812 203.0.113.3/32
peer pc wg-b gw-b1-wg0 51821 203.0.113.10/32,192.0.2.0/24
peer gw-a1 wg0 pc-wg-a 51801 203.0.113.1/32
peer gw-a2 wg0 pc-wg-a 51801 203.0.113.1/32
peer gw-b1 wg0 pc-wg-b 51802 203.0.113.9/32
ip -n pc route add 203.0.113.2/32 dev wg-a
ip -n pc route add 203.0.113.3/32 dev wg-a
ip -n pc route add 203.0.113.10/32 dev wg-b
ip -n pc route add 192.0.2.1/32 dev wg-a
ip -n gw-a1 route add 203.0.113.1/32 dev wg0
ip -n gw-a2 route add 203.0.113.1/32 dev wg0
ip -n gw-b1 route add 203.0.113.9/32 dev wg0
for gw in gw-a1 gw-a2 gw-b1; do
  printf '%s\n' "$FIREWALL" | ip netns exec "$gw" nft -f -
  ip netns exec "$gw" sysctl -qw net.ipv4.ip_forward=1
done
for key in gw-a1-wg0 gw-a2-wg0 gw-b1-wg0 pc-wg-a pc-wg-b; do echo "public $key $(public "$key")"; done
echo "tunnels ready"
END
)

setup_tunnels() {
  local output
  output=$({
    printf 'FIREWALL=%s\n' "$(sq "$GATEWAY_FIREWALL")"
    printf '%s\n' "$GUEST_TUNNELS"
  } | guest_run 30) || true
  [ "$(tail -n 1 <<<"$output")" = "tunnels ready" ] || die "could not set up the tunnels: $(tail -n 3 <<<"$output")"
  say "tunnels are up; public keys:"
  sed -n 's/^public /  /p' <<<"$output"
}

setup_guest_network() {
  local marks output
  marks="MARK_A=mark-a-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n') MARK_B=mark-b-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  output=$({
    printf 'NAMESPACES="%s" MAC_a=%s MAC_b=%s MARK_ADDRESS=%s %s\n' "$GUEST_NAMESPACES" "$(guest_mac a)" "$(guest_mac b)" "$MARK_ADDRESS" "$marks"
    printf '%s\n' "$GUEST_NETWORK"
  } | guest_run 30) || true
  [ "$output" = "network ready" ] || die "could not set up the guest's network: $(tail -n 3 <<<"$output")"
}

# sq TEXT: TEXT in single quotes for sh.
sq() {
  local q="'"
  printf "'%s'" "${1//$q/$q\\$q$q}"
}

# in_ns NAMESPACE SECONDS: runs the shell script on stdin as nobody, without
# capabilities, in a namespace of the guest. BusyBox's setpriv cannot change
# the user, so su does that, with no_new_privs set first.
in_ns() {
  local script
  script=$(cat)
  guest_run "$2" <<END
ip netns exec $1 busybox setpriv --nnp su -s /bin/sh nobody -c 'exec sh -s' <<'LEYLINE_CLIENT'
$script
LEYLINE_CLIENT
END
}

# identity_from NAMESPACE: the SSH key and certificate fingerprint at
# 192.0.2.1, as seen from that namespace, in the format of identity/.
identity_from() {
  in_ns "$1" 20 <<END
ssh=\$(ssh-keyscan -T 3 -t ed25519 $ROUTER 2>/dev/null | grep '^[^#]')
tls=\$(timeout 5 openssl s_client -connect $ROUTER:443 </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null | sed 's/.*=//; s/://g' | tr 'A-F' 'a-f')
printf '%s|%s\n' "\$ssh" "\$tls"
END
}
recorded_identity() { printf '%s|%s\n' "$(cat "$LAB/identity/$1.ssh")" "$(cat "$LAB/identity/$1.tls")"; }

# rros SITE COMMAND: runs a RouterOS command over SSH from the site's first
# gateway, with the recorded key. The password passes only through the
# control channel, the guest's RAM and pipes, never through arguments.
rros() {
  local password key
  password=$(cat "$LAB/secrets/$1")
  key=$(cat "$LAB/identity/$1.ssh")
  in_ns "gw-${1}1" 30 <<END | tr -d '\r'
known=\$(mktemp)
printf '%s\n' $(sq "$key") >"\$known"
command=\$(cat <<'LEYLINE_COMMAND'
$2
LEYLINE_COMMAND
)
printf '%s\n' $(sq "$password") | sshpass -d 0 ssh -F none -l admin -o StrictHostKeyChecking=yes \
  -o "UserKnownHostsFile=\$known" -o GlobalKnownHostsFile=/dev/null -o PubkeyAuthentication=no \
  -o NumberOfPasswordPrompts=1 -o ConnectTimeout=5 $ROUTER "\$command" 2>/dev/null
END
}

start_routes_router() { # SITE
  local ports
  read -r -a ports <<<"$(link_ports "$1")"
  start_vm "$(routes_router "$1")" "$1" routes.qcow2 "container:$ROUTES_NET" \
    "$(dgram net0 "${ports[0]}" "${ports[1]}")"
}

# Waits until the site's router answers its first gateway, and stops unless
# it has the recorded identity. Routes mode never records an identity.
wait_router() { # SITE
  local seen="" begin=$SECONDS
  while [ $((SECONDS - begin)) -lt 90 ]; do
    running "$(routes_router "$1")" || die "the QEMU of lab-$1 stopped"
    seen=$(identity_from "gw-${1}1") || seen=""
    [[ $seen == ?*"|"?* ]] && break
    sleep 1
  done
  [[ $seen == ?*"|"?* ]] || die "lab-$1 does not answer SSH and HTTPS in routes mode"
  [ "$seen" = "$(recorded_identity "$1")" ] || die "lab-$1 has an unexpected SSH host key or certificate in routes mode"
  say "lab-$1 answers with its recorded identity after $((SECONDS - begin)) s"
}

# Starts routes mode from nothing: new overlays over configured.qcow2, which
# stays read-only, and a new guest. current.qcow2 is never used here.
start_routes() {
  local site ports guest_args=()
  stop_routes
  pod image exists "$QEMU_IMAGE" || die "there is no router image, run up first"
  for site in $SITES; do
    [ -f "$LAB/$site/configured.qcow2" ] && [ -f "$LAB/identity/$site.ssh" ] && [ -f "$LAB/identity/$site.tls" ] ||
      die "lab-$site is not set up, or has no recorded identity, run up first"
  done
  guard $((1 * GB))
  for site in $SITES; do
    in_disks "$site" qemu-img create -q -f qcow2 -b configured.qcow2 -F qcow2 routes.qcow2
  done
  start_routes_net
  for site in $SITES; do
    start_routes_router "$site"
    read -r -a ports <<<"$(link_ports "$site")"
    guest_args+=(-netdev "$(dgram "link-$site" "${ports[1]}" "${ports[0]}")"
      -device "virtio-net-pci,netdev=link-$site,mac=$(guest_mac "$site")")
  done
  say "starting the guest with a link to each router"
  start_guest "${guest_args[@]}"
  setup_guest_network
  for site in $SITES; do wait_router "$site"; done
  setup_tunnels
}

routes_running() {
  local site
  running "$ROUTES_NET" && running "$ROUTES_GUEST" || return 1
  for site in $SITES; do running "$(routes_router "$site")" || return 1; done
}

# --- Checks -------------------------------------------------------------------

in_net() { pod_in exec -i --user nobody "$ROUTES_NET" sh -c "$1" </dev/null; } # SHELL-SCRIPT
in_container() { pod_in exec -i --user nobody "$1" sh -c "$2" </dev/null; }    # CONTAINER SHELL-SCRIPT
on_guest() { guest_run "${2:-10}" <<<"$1"; }                                     # SCRIPT [SECONDS]
# The exit code of a script in the guest.
code_of() { guest_run 10 <<<"$1" >/dev/null 2>&1 && echo 0 || echo $?; }

# effective_caps CONTAINER: the name and effective capabilities of its main process.
effective_caps() {
  local pid
  running "$1" || return 1
  pid=$(pod container inspect -f '{{.State.Pid}}' "$1") || return 1
  awk '/^(Name|CapEff):/ { printf "%s ", $2 }' "/proc/$pid/status"
}

# settings CONTAINER: the limits and rights that Podman reports.
settings() {
  pod container inspect -f '{{.HostConfig.Memory}} {{.HostConfig.MemorySwap}} {{.HostConfig.PidsLimit}} {{.HostConfig.ReadonlyRootfs}} {{len .HostConfig.CapAdd}} {{len .HostConfig.PortBindings}} {{.HostConfig.RestartPolicy.Name}}' "$1"
}
# Podman 6.2.0 does not list --device in HostConfig.Devices, so look in /dev.
# These are the entries that Podman puts in every container.
PODMAN_DEV="core fd full mqueue null ptmx pts random shm stderr stdin stdout tty urandom zero "
devices_beyond() { in_container "$1" 'ls /dev' | grep -vxF -f <(tr ' ' '\n' <<<"$PODMAN_DEV" | grep .) | tr '\n' ' '; }

# The shared namespace's sockets: local addresses of UDP sockets, and the
# number of TCP sockets. Only the four link ports may be there.
net_sockets() {
  # shellcheck disable=SC2016 # expanded by awk in the container
  in_net 'awk "NR > 1 { print \$2 }" /proc/net/udp | sort | tr "\n" " "; cat /proc/net/tcp /proc/net/tcp6 2>/dev/null | grep -vc "local_address"'
}
expected_sockets() {
  local port
  for port in 7101 7102 7201 7202; do printf '0100007F:%04X\n' "$port"; done | sort | tr '\n' ' '
  echo 0
}

# Check 1 of the design, and the rights and limits of each container.
test_routes_containers() {
  local site container
  check "the shared namespace has only lo" [ "$(in_net 'ls /sys/class/net | tr "\n" " "')" = "lo " ]
  check "the shared namespace has no route at all" [ "$(in_net 'grep -vc "^Iface" /proc/net/route')" = 0 ]
  check "the shared namespace has only the four link sockets on 127.0.0.1, and no TCP socket" \
    [ "$(net_sockets)" = "$(expected_sockets)" ]
  check "the namespace owner (sleep) has no capabilities" [ "$(effective_caps "$ROUTES_NET")" = "sleep 0000000000000000 " ]
  check "the namespace owner has its limits and no rights" [ "$(settings "$ROUTES_NET")" = "67108864 67108864 16 true 0 0 no" ]
  check "the namespace owner has only Podman's usual /dev entries" [ -z "$(devices_beyond "$ROUTES_NET")" ]
  check "the guest's container uses the shared namespace" \
    [ "$(in_net 'readlink /proc/self/ns/net')" = "$(in_container "$ROUTES_GUEST" 'readlink /proc/self/ns/net')" ]
  check "the guest (QEMU) has no capabilities" [ "$(effective_caps "$ROUTES_GUEST")" = "qemu-system-x86 0000000000000000 " ]
  check "the guest's container has its limits and no rights" [ "$(settings "$ROUTES_GUEST")" = "1006632960 1006632960 64 true 0 0 no" ]
  check "the guest's container has only /dev/kvm in addition" [ "$(devices_beyond "$ROUTES_GUEST")" = "kvm " ]
  for site in $SITES; do
    container=$(routes_router "$site")
    check "lab-$site's container uses the shared namespace" \
      [ "$(in_net 'readlink /proc/self/ns/net')" = "$(in_container "$container" 'readlink /proc/self/ns/net')" ]
    check "lab-$site (QEMU) has no capabilities" [ "$(effective_caps "$container")" = "qemu-system-x86 0000000000000000 " ]
    check "lab-$site's container has its limits and no rights" [ "$(settings "$container")" = "1073741824 1073741824 64 true 0 0 no" ]
    check "lab-$site's container has only /dev/kvm in addition" [ "$(devices_beyond "$container")" = "kvm " ]
  done
}

test_guest_base() {
  local version=${KERNEL_PACKAGE#*=}
  version=${version%-r*}-${version##*-r}-virt
  check "the guest answers a request (control)" [ "$(on_guest 'echo control')" = control ]
  check "a failing request reports its exit code (control)" [ "$(code_of 'exit 3')" = 3 ]
  check "the guest runs kernel $version" [ "$(on_guest 'uname -r')" = "$version" ]
  check "the guest has no file system on a disk" [ "$(on_guest "grep -c '^/dev/' /proc/mounts")" = 0 ]
  # shellcheck disable=SC2016 # expanded by the client in the guest
  check "a test client runs as nobody without capabilities" \
    [ "$(in_ns pc 10 <<<'echo "$(id -u) $(grep -E "^Cap(Eff|Prm|Amb):" /proc/self/status | tr -s "\t" " " | tr "\n" " ")"')" = "65534 CapPrm: 0000000000000000 CapEff: 0000000000000000 CapAmb: 0000000000000000 " ]
  say "guest memory in KiB, total and available: $(on_guest "awk '/^MemTotal:/ { t = \$2 } /^MemAvailable:/ { a = \$2 } END { print t, a }' /proc/meminfo")"
}

# describe NAMESPACE: its links, IPv4 addresses, main routes, rules,
# forwarding, IPv6 and number of nftables lines. "root" is the guest's own.
describe() {
  local ex=""
  [ "$1" = root ] || ex="ip netns exec $1"
  on_guest "$(
    cat <<END
echo "links \$($ex sh -c 'cd /sys/class/net && echo *')"
echo "addresses \$($ex ip -o -4 address show | awk '{ print \$2, \$4 }' | sort | tr '\n' ';')"
echo "routes \$($ex ip -4 route show table main | sed 's/ *\$//' | sort | tr '\n' ';')"
echo "rules \$($ex ip -4 rule show | tr -s ' \t' ' ' | tr '\n' ';')"
echo "forwarding \$($ex cat /proc/sys/net/ipv4/ip_forward)"
echo "ipv6-off \$($ex cat /proc/sys/net/ipv6/conf/all/disable_ipv6)"
echo "nftables \$($ex nft list ruleset | sed -E 's/counter packets [0-9]+ bytes [0-9]+/counter/; s/^[[:space:]]+//' | grep -v '^\$' | tr '\n' ';')"
END
  )"
}
normal_nft() { sed -E 's/counter packets [0-9]+ bytes [0-9]+/counter/; s/^[[:space:]]+//' | grep -v '^$' | tr '\n' ';'; }
expected_description() { # NAMESPACE
  local links="eth0 lo" address tunnel forwarding=0 nft=""
  address=$(ns_address "$1")
  tunnel=$(tunnel_address "$1")
  case $1 in
    root | transit) links=lo ;;
    pc) links="lo wg-a wg-b" ;;
    gw-*) links="eth0 lo wg0" forwarding=1 nft=$(normal_nft <<<"$GATEWAY_FIREWALL") ;;
    site-a) links="br0 lo p-gw-a1 p-gw-a2 p-mark-a uplink" ;;
    site-b) links="br0 lo p-gw-b1 p-mark-b uplink" ;;
  esac
  echo "links $links"
  if [ -n "$tunnel" ]; then
    echo "addresses eth0 $address/24;lo 127.0.0.1/8;wg0 $tunnel/32;"
    printf '%s\n' "192.0.2.0/24 dev eth0 proto kernel scope link src $address" \
      "$(tunnel_address "pc-wg-$(gateway_site "$1")") dev wg0 scope link" | LC_ALL=C sort | tr '\n' ';' | sed 's/^/routes /'
    echo
  elif [ -n "$address" ]; then
    echo "addresses eth0 $address/24;lo 127.0.0.1/8;"
    echo "routes 192.0.2.0/24 dev eth0 proto kernel scope link src $address;"
  elif [ "$1" = pc ]; then
    echo "addresses lo 127.0.0.1/8;wg-a 203.0.113.1/32;wg-b 203.0.113.9/32;"
    printf '%s\n' "192.0.2.1 dev wg-a scope link" "203.0.113.2 dev wg-a scope link" \
      "203.0.113.3 dev wg-a scope link" "203.0.113.10 dev wg-b scope link" | LC_ALL=C sort | tr '\n' ';' | sed 's/^/routes /'
    echo
  elif [ "$1" = root ]; then
    # The guest's own lo is never turned on: nothing runs there.
    echo "addresses "
    echo "routes "
  else
    echo "addresses lo 127.0.0.1/8;"
    echo "routes "
  fi
  echo "rules 0: from all lookup local;32766: from all lookup main;32767: from all lookup default;"
  echo "forwarding $forwarding"
  echo "ipv6-off 1"
  echo "nftables $nft"
}

# Check 3: every namespace is exactly as expected. Only the gateways forward.
test_guest_namespaces() {
  local ns
  check "the guest has exactly the expected namespaces" \
    [ "$(on_guest 'ip netns list | cut -d " " -f 1 | sort | tr "\n" " "')" = "$TUNNEL_NAMESPACES " ]
  for ns in root $TUNNEL_NAMESPACES; do
    check "namespace $ns has exactly its links, addresses, routes, rules, forwarding, IPv6 and firewall" \
      [ "$(describe "$ns")" = "$(expected_description "$ns")" ]
  done
}

ns_connects() { in_ns "$1" 15 <<<"nc -w 3 $2 $3 </dev/null >/dev/null 2>&1"; } # NAMESPACE ADDRESS PORT
ns_fetches() { in_ns "$1" 15 <<<"curl -fsS -m 5 http://$2:8080/ 2>/dev/null"; }   # NAMESPACE ADDRESS
router_fetch() { rros "$1" "/tool/fetch url=\"$2\" output=user duration=5s" || true; } # SITE URL
router_gets() { [[ $(router_fetch "$1" "$2") == *"$3"* ]]; }                          # SITE URL TEXT
mark_of() { on_guest "sed -n 's/^$1 //p' /run/leyline-marks"; }

# Checks 4 to 6 without tunnels, and the identities through both gateways.
test_sites() {
  local site other mark other_mark gw
  for site in $SITES; do
    other=$(other_site "$site")
    mark=$(mark_of "mark-$site")
    other_mark=$(mark_of "mark-$other")
    for gw in $(gateways "$site"); do
      check "$gw sees lab-$site with its recorded SSH key and certificate" \
        [ "$(identity_from "$gw")" = "$(recorded_identity "$site")" ]
      check "$gw reaches the marker of site $site" [ "$(ns_fetches "$gw" "$MARK_ADDRESS")" = "$mark" ]
    done
    check "lab-$site fetches the marker of its own site (control)" router_gets "$site" "http://$MARK_ADDRESS:8080/" "$mark"
    for gw in $(gateways "$other"); do
      refuse "$gw does not reach the marker of site $site" [ "$(ns_fetches "$gw" "$MARK_ADDRESS")" = "$mark" ]
    done
    refuse "lab-$other does not fetch the marker of site $site" router_gets "$other" "http://$MARK_ADDRESS:8080/" "$mark"
    check "lab-$other fetches the marker of its own site instead (control)" router_gets "$other" "http://$MARK_ADDRESS:8080/" "$other_mark"
  done
  refuse "pc reaches no marker" ns_fetches pc "$MARK_ADDRESS"
  # With one router off, its gateways must not find the other router.
  for site in $SITES; do
    other=$(other_site "$site")
    check "lab-$site shuts down cleanly" power_off "$(routes_router "$site")"
    refuse "gw-${site}1 reaches nothing at $ROUTER while lab-$site is off" ns_connects "gw-${site}1" "$ROUTER" 22
    check "gw-${other}1 still sees lab-$other (control)" [ "$(identity_from "gw-${other}1")" = "$(recorded_identity "$other")" ]
    remove "$(routes_router "$site")"
    start_routes_router "$site"
    wait_router "$site"
  done
}
gateways() { if [ "$1" = a ]; then echo gw-a1 gw-a2; else echo gw-b1; fi; }

# Check 7: echo requests of a random size from each router to its first
# gateway are counted on both bridges. They must appear only on their own.
bridge_count() { # SITE SIZE
  on_guest "ip netns exec site-$1 nft list table bridge leyline | sed -n 's/.*ip length $2 .*counter packets \([0-9]*\) .*/\1/p'"
}
test_links() {
  local site other size count gw s
  for site in $SITES; do
    on_guest "ip netns exec site-$site nft add table bridge leyline"
    on_guest "ip netns exec site-$site nft add chain bridge leyline forward '{ type filter hook forward priority filter; }'"
  done
  for site in $SITES; do
    other=$(other_site "$site")
    gw="gw-${site}1"
    size=$((1000 + RANDOM % 400))
    for s in $SITES; do on_guest "ip netns exec site-$s nft add rule bridge leyline forward ip length $size icmp type echo-request counter"; done
    rros "$site" "/ping $(ns_address "$gw") count=10 size=$size interval=100ms" >/dev/null || true
    count=$(bridge_count "$site" "$size")
    check "10 echo requests of $size bytes from lab-$site appear on the bridge of site $site" [ "${count:-0}" -ge 10 ]
    check "none of them appears on the bridge of site $other" [ "$(bridge_count "$other" "$size")" = 0 ]
  done
  for site in $SITES; do on_guest "ip netns exec site-$site nft delete table bridge leyline"; done
}

# --- Tunnel tests (step 4) ------------------------------------------------------

pc_route() { on_guest "ip -n pc route replace $ROUTER/32 dev $1"; } # wg-a|wg-b
# pc's routes go when its interfaces go down, so they are set again.
pc_tunnels_up() {
  on_guest "set -e
ip -n pc link set wg-a up
ip -n pc link set wg-b up
ip -n pc route replace 203.0.113.2/32 dev wg-a
ip -n pc route replace 203.0.113.3/32 dev wg-a
ip -n pc route replace 203.0.113.10/32 dev wg-b
ip -n pc route replace $ROUTER/32 dev wg-a"
}
# choose_peer GATEWAY: the peer on wg-a that has the site's range.
choose_peer() {
  local other="gw-a2"
  [ "$1" = gw-a1 ] || other="gw-a1"
  on_guest "set -e
ip netns exec pc wg set wg-a peer \$(wg pubkey </run/wg/$1-wg0.key) allowed-ips $(tunnel_address "$1")/32,192.0.2.0/24
ip netns exec pc wg set wg-a peer \$(wg pubkey </run/wg/$other-wg0.key) allowed-ips $(tunnel_address "$other")/32"
}
# The site's range is on exactly the chosen peer of wg-a.
range_on() { # GATEWAY
  local key
  key=$(on_guest "wg pubkey </run/wg/$1-wg0.key") || return 1
  [ "$(on_guest 'ip netns exec pc wg show wg-a allowed-ips' | grep -F 192.0.2.0/24 | cut -f 1)" = "$key" ]
}

# observations: for each gateway, pc's received and sent bytes for its peer,
# and the gateway's count of packets from its tunnel to the router.
observations() {
  # shellcheck disable=SC2016 # expanded in the guest
  on_guest '
for gw in gw-a1 gw-a2 gw-b1; do
  key=$(wg pubkey </run/wg/$gw-wg0.key)
  bytes=$(for i in wg-a wg-b; do ip netns exec pc wg show $i transfer; done | awk -v k="$key" "\$1 == k { print \$2, \$3 }")
  packets=$(ip netns exec $gw nft list chain ip leyline forward | sed -n "s/.*ip daddr 192.0.2.1 counter packets \([0-9]*\) .*/\1/p")
  echo "$gw ${bytes:-none none} ${packets:-none}"
done'
}
# deltas BEFORE AFTER: per gateway, the growth of received bytes, sent bytes
# and packets.
deltas() {
  awk 'NR == FNR { rx[$1] = $2; tx[$1] = $3; p[$1] = $4; next }
    { print $1, $2 - rx[$1], $3 - tx[$1], $4 - p[$1] }' <(echo "$1") <(echo "$2")
}

# probe RUN SITE: from pc, 80 echo requests of 1000 bytes, which is more than
# 64 KiB each way, and one SSH login as probe-RUN with a wrong password, which
# the router logs with its source address. The ping runs as root in pc: it is
# traffic for the measurement, not a test client.
probe() {
  on_guest "ip netns exec pc ping -q -c 80 -s 1000 -A -W 2 $ROUTER >/dev/null 2>&1; true" 60 >/dev/null
  in_ns pc 30 <<END >/dev/null
known=\$(mktemp)
printf '%s\n' $(sq "$(cat "$LAB/identity/$2.ssh")") >"\$known"
printf '%s\n' wrong-$1 | sshpass -d 0 ssh -F none -l probe-$1 -o StrictHostKeyChecking=yes \
  -o "UserKnownHostsFile=\$known" -o GlobalKnownHostsFile=/dev/null -o PubkeyAuthentication=no \
  -o NumberOfPasswordPrompts=1 -o ConnectTimeout=5 $ROUTER true >/dev/null 2>&1
true
END
}
# Sources of the router's log lines about probe-RUN.
probe_sources() { # SITE RUN
  rros "$1" ":foreach l in=[/log/find where message~\"probe-$2\"] do={:put [/log/get \$l message]}" |
    sed -n 's/.* from \([0-9.]*\) via ssh.*/\1/p' | sort -u | tr '\n' ' '
}

IDLE_BYTES=0 IDLE_PACKETS=0
# An idle run as long as a probe sets the limit for the peers that must not
# carry the traffic.
measure_idle() {
  local before after
  before=$(observations)
  sleep 12
  after=$(observations)
  read -r IDLE_BYTES IDLE_PACKETS < <(deltas "$before" "$after" |
    awk '{ b = ($2 > $3 ? $2 : $3); if (b > mb) mb = b; if ($4 > mp) mp = $4 } END { print mb + 0, mp + 0 }')
  say "idle run of 12 s: at most $IDLE_BYTES bytes and $IDLE_PACKETS packets for any peer"
}

# identifies GATEWAY CASE: one probe, then all three observations must name
# the gateway, and only it.
# shellcheck disable=SC2016 # awk programs
identifies() {
  local gw=$1 run site before after growth
  site=$(gateway_site "$gw")
  run=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  before=$(observations)
  probe "$run" "$site"
  after=$(observations)
  growth=$(deltas "$before" "$after")
  say "$2, run $run: growth per gateway (received bytes, sent bytes, packets): $(tr '\n' ';' <<<"$growth")"
  check "$2: pc's counters for $gw's peer grew by at least 64 KiB each way" \
    awk -v g="$gw" '$1 == g { ok = ($2 >= 65536 && $3 >= 65536) } END { exit !ok }' <<<"$growth"
  check "$2: pc's counters for the other peers grew no more than in the idle run" \
    awk -v g="$gw" -v l="$IDLE_BYTES" '$1 != g && ($2 > l || $3 > l) { bad = 1 } END { exit bad }' <<<"$growth"
  check "$2: $gw counted at least 80 packets from its tunnel to the router" \
    awk -v g="$gw" '$1 == g { ok = ($4 >= 80) } END { exit !ok }' <<<"$growth"
  check "$2: the other gateways counted no more than in the idle run" \
    awk -v g="$gw" -v l="$IDLE_PACKETS" '$1 != g && $4 > l { bad = 1 } END { exit bad }' <<<"$growth"
  check "$2: lab-$site logged the probe only from $gw's address" [ "$(probe_sources "$site" "$run")" = "$(ns_address "$gw") " ]
  check "$2: lab-$(other_site "$site") did not log the probe" [ -z "$(probe_sources "$(other_site "$site")" "$run")" ]
}

test_tunnels() {
  local site other
  # R1: the route alone chooses the router.
  check "R1: with the route on wg-a, pc sees lab-a" [ "$(identity_from pc)" = "$(recorded_identity a)" ]
  pc_route wg-b
  check "R1: with the route on wg-b, pc sees lab-b" [ "$(identity_from pc)" = "$(recorded_identity b)" ]
  pc_route wg-a
  check "R1: with the route on wg-a again, pc sees lab-a" [ "$(identity_from pc)" = "$(recorded_identity a)" ]

  # R3 and the three observations, with each peer as the expected one.
  measure_idle
  check "the site's range is on gw-a1's peer of wg-a" range_on gw-a1
  identifies gw-a1 "R3, gw-a1 chosen"
  choose_peer gw-a2
  check "after the change, the site's range is on gw-a2's peer of wg-a" range_on gw-a2
  identifies gw-a2 "R3, gw-a2 chosen"
  choose_peer gw-a1
  check "after the change back, the site's range is on gw-a1's peer of wg-a" range_on gw-a1
  identifies gw-a1 "R3, gw-a1 chosen again"
  pc_route wg-b
  identifies gw-b1 "R1, route on wg-b"
  pc_route wg-a

  # The gateways forward only to the router.
  on_guest "ip -n pc route add $MARK_ADDRESS/32 dev wg-a"
  check "gw-a1 itself reaches the marker of site a (control)" [ "$(ns_fetches gw-a1 "$MARK_ADDRESS")" = "$(mark_of mark-a)" ]
  refuse "pc does not reach the marker through gw-a1, which forwards only to $ROUTER" ns_fetches pc "$MARK_ADDRESS"
  on_guest "ip -n pc route del $MARK_ADDRESS/32 dev wg-a"
  check "pc still reaches $ROUTER through gw-a1 (control)" ns_connects pc "$ROUTER" 22

  # Check 5 with tunnels: with one router off, its tunnel reaches nothing,
  # and the other tunnel still reaches the other router.
  for site in $SITES; do
    other=$(other_site "$site")
    check "lab-$site shuts down cleanly" power_off "$(routes_router "$site")"
    pc_route "wg-$site"
    refuse "wg-$site reaches nothing at $ROUTER while lab-$site is off" ns_connects pc "$ROUTER" 22
    pc_route "wg-$other"
    check "wg-$other still reaches lab-$other (control)" [ "$(identity_from pc)" = "$(recorded_identity "$other")" ]
    pc_route wg-a
    remove "$(routes_router "$site")"
    start_routes_router "$site"
    wait_router "$site"
  done

  # Check 6: with all tunnels down, pc reaches neither site.
  on_guest "ip -n pc link set wg-a down; ip -n pc link set wg-b down"
  refuse "with both tunnels down, pc reaches nothing at $ROUTER" ns_connects pc "$ROUTER" 22
  refuse "with both tunnels down, pc has no route to $ROUTER" on_guest "ip -n pc route get $ROUTER"
  pc_tunnels_up
  check "with the tunnels up again, pc sees lab-a (control)" [ "$(identity_from pc)" = "$(recorded_identity a)" ]
}

# Each namespace with a link reaches its router, pc reaches it through its
# tunnel, and each router fetches its own marker.
routes_controls() { # before|after
  local ns site
  check "pc connects to $ROUTER through wg-a, $1 the isolation checks (control)" ns_connects pc "$ROUTER" 22
  for ns in gw-a1 gw-a2 gw-b1 mark-a mark-b; do
    check "$ns connects to $ROUTER on its site, $1 the isolation checks (control)" ns_connects "$ns" "$ROUTER" 22
  done
  for site in $SITES; do
    check "lab-$site fetches its own marker, $1 the isolation checks (control)" \
      router_gets "$site" "http://$MARK_ADDRESS:8080/" "$(mark_of "mark-$site")"
  done
}

# Check 2: nothing in routes mode reaches the internet or the host's LAN
# address. The controls are the ones of the default tests.
test_routes_isolation() {
  local internet lan ns site
  internet=$(getent ahostsv4 download.mikrotik.com | awk 'NR == 1 { print $1 }') || true
  lan=$(ip -4 route get "${internet:-$ROUTER}" | sed -n 's/.* src \([0-9.]*\).*/\1/p')
  routes_controls before

  if [ -n "$internet" ] && host_connects "$internet" 443; then
    result PASS "the host reaches the internet (control)"
    for ns in pc gw-a1 gw-a2 gw-b1 mark-a mark-b; do
      refuse "$ns does not reach the internet" ns_connects "$ns" "$internet" 443
    done
    for site in $SITES; do
      refuse "lab-$site does not reach the internet" router_gets "$site" "https://$internet/" "status: finished"
    done
  else
    result "NOT TESTED" "the internet: the control connection from the host failed"
  fi
  start_lan_listener "$lan"
  if [ -n "$LAN_PORT" ] && host_connects "$lan" "$LAN_PORT"; then
    result PASS "the host reaches the listener on its LAN address (control)"
    for ns in pc gw-a1 gw-a2 gw-b1 mark-a mark-b; do
      refuse "$ns does not reach the host's LAN address" ns_connects "$ns" "$lan" "$LAN_PORT"
    done
    for site in $SITES; do
      refuse "lab-$site does not reach the host's LAN address" router_gets "$site" "http://$lan:$LAN_PORT/" "status: finished"
    done
    check "the listener still answers the host afterwards (control)" host_connects "$lan" "$LAN_PORT"
  else
    result "NOT TESTED" "the host's LAN address: no address, no python3, or the control connection failed"
  fi
  stop_lan_listener
  routes_controls after
  result "NOT TESTED" "other devices on the LAN, because the lab never contacts them"
  result "NOT TESTED" "the trap, which routes-trap-test checks (step 5)"
}

# A file in the guest's RAM must be gone after a reset.
test_routes_reset() {
  local site
  check "a file is written in the guest" [ "$(on_guest 'echo changed >/run/leyline-change && cat /run/leyline-change')" = changed ]
  for site in $SITES; do
    rros "$site" "/system/note/set note=routes-$site show-at-login=no" >/dev/null || true
    check "a change on lab-$site is made" [ "$(rros "$site" ':put [/system/note/get note]')" = "routes-$site" ]
  done
  start_routes
  check "the file is gone after the reset" [ "$(on_guest 'test -e /run/leyline-change && echo there || echo gone')" = gone ]
  for site in $SITES; do
    check "the change on lab-$site is gone after the reset" [ -z "$(rros "$site" ':put [/system/note/get note]')" ]
  done
}

# --- Faults and the host's network state ---------------------------------------

# Hashes of the host's interface names, routes, rules and WireGuard module.
# Only the hashes are printed, never the values. IPv6 lifetimes change by
# themselves, so they are left out.
host_hashes() {
  local part
  for part in links routes4 routes6 rules4 rules6 wireguard; do
    printf '%s %s\n' "$part" "$(host_network "$part" | sha256sum | cut -c 1-16)"
  done
}
host_network() {
  case $1 in
    links) ip -o link show | awk -F ': ' '{ print $2 }' | sort ;;
    routes4) ip -4 route show table all | sort ;;
    routes6) ip -6 route show table all | sed -E 's/ expires [0-9]+sec//' | sort ;;
    rules4) ip -4 rule show ;;
    rules6) ip -6 rule show ;;
    wireguard) if [ -d /sys/module/wireguard ]; then echo loaded; else echo absent; fi ;;
  esac
}

# --- Commands -------------------------------------------------------------------

cmd_routes_up() {
  check_host
  open_lab
  refuse_routers
  say "routes-up: lab ${ID:0:8}, process $$"
  current_guest
  if routes_running; then
    say "routes mode is already running"
    return 0
  fi
  start_routes
}

cmd_routes_reset() {
  check_host
  open_lab
  refuse_routers
  current_guest
  start_routes
}

cmd_routes_test() {
  local containers
  check_host
  open_lab
  refuse_routers
  routes_running || die "routes mode is not running, run routes-up first"
  test_routes_containers
  test_guest_base
  test_guest_namespaces
  test_sites
  test_links
  test_tunnels
  test_routes_isolation
  say "memory in use:"
  mapfile -t containers < <(lab_containers)
  [ "${#containers[@]}" -gt 0 ] || die "could not list the lab's containers"
  pod stats --no-stream --format '  {{.Name}} {{.MemUsage}}' "${containers[@]}"
  test_routes_reset
  say "disk in use: $(($(lab_bytes) / 1000000)) MB including images"
  say "$FAILED test(s) failed"
  [ "$FAILED" -eq 0 ]
}

# Only reads. Prints hashes, never the host's network data itself.
cmd_host_hashes() {
  check_lab
  host_hashes
}

# fault-signal SIGNAL COMMAND: sends a signal to the oldest process of this
# user that runs exactly "bash -s -- COMMAND", which is how lab.sh starts a
# lab command. For the tests of interruptions. It never takes the lock.
cmd_fault_signal() {
  local pid
  check_lab
  pid=$(pgrep -o -u "$(id -u)" -x -f "bash -s -- $2") || die "no running $2 command was found"
  kill -s "$1" "$pid"
  say "sent SIG$1 to $2"
}

# Stops the guest's QEMU at once, as a crash would.
cmd_fault_kill_guest() {
  check_lab
  running "$ROUTES_GUEST" || die "the guest is not running"
  pod kill --signal KILL "$(own_id "$ROUTES_GUEST")" >/dev/null
  say "sent SIGKILL to the guest's QEMU"
}
