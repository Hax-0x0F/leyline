# shellcheck shell=bash
# The part of the lab that runs on the Linux host. lab.sh sends it there.
set -euo pipefail
umask 077

CHR_VERSION=7.24.7
CHR_URL=https://download.mikrotik.com/routeros/$CHR_VERSION/chr-$CHR_VERSION.img.zip
CHR_SIZE=45287999
# Published by MikroTik next to the image, in <CHR_URL>.sha256.
CHR_SHA256=fc690ac62f0244586baafeb6fc886f277a371ec31b6e7cccb61d237e848cdb6e

# Alpine 3.24.4, a Docker Official Image.
BASE_IMAGE=docker.io/library/alpine@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf
QEMU_IMAGE=localhost/leyline-lab-qemu:1
QEMU_PACKAGE=qemu-system-x86_64=11.0.5-r0
QEMU_PACKAGES=("$QEMU_PACKAGE" qemu-img=11.0.5-r0 socat=1.8.1.3-r0 iproute2-minimal=7.0.0-r0 ethtool=7.0-r0)
CLIENT_IMAGE=localhost/leyline-lab-client:1
CLIENT_PACKAGES=(openssh-client-default=10.3_p1-r2 sshpass=1.10-r0 curl=8.23.0-r0 openssl=3.5.10-r0)
# The guest of prototype 3. Its package versions are in routes.sh.
ROUTES_IMAGE=localhost/leyline-lab-routes:1
ROUTES_BUILD=leyline-lab-routes-build
ROUTES_GUEST=leyline-lab-routes-guest
# Routes mode: the namespace owner, and the routers in its namespace.
ROUTES_NET=leyline-lab-routes-net
ROUTES_ROUTERS=(leyline-lab-routes-a leyline-lab-routes-b)

ROUTER=192.0.2.1
CLIENT=192.0.2.2
LABEL=leyline.lab.id
SITES="a b"
# Every container and image that the lab creates, and nothing else. Within a
# site, the client goes last, because the others use its namespace. In routes
# mode, the namespace owner goes last for the same reason.
CONTAINERS=(leyline-lab-build "$ROUTES_BUILD" "$ROUTES_GUEST" "${ROUTES_ROUTERS[@]}" "$ROUTES_NET"
  leyline-lab-{a,b}-{setup,disks,router,wire,client})
IMAGES=("$QEMU_IMAGE" "$CLIENT_IMAGE" "$ROUTES_IMAGE")

GB=1000000000
MIN_START=$((25 * GB))
MIN_RUN=$((20 * GB))
MAX_LAB=$((6 * GB))
MIN_RAM_KB=$((5 * 1024 * 1024))

HOME_DIR=$(cd "$HOME" && pwd -P)
LAB=$HOME_DIR/leyline-lab
MARKER=$LAB/marker
ID=""

say() { printf '%s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# stdin is the program itself and fd 9 is the lock. No child may get either.
pod() { command podman "$@" 9<&- </dev/null; }
pod_in() { command podman "$@" 9<&-; }

name() { echo "leyline-lab-$1-$2"; }
# Both look at the label as well as the name, so they never match a container
# that the lab did not create.
running() {
  [ "$(pod container inspect -f "{{.State.Running}} {{index .Config.Labels \"$LABEL\"}}" "$1" 2>/dev/null)" = "true $ID" ]
}
own_id() { pod ps -aq --filter "name=^$1\$" --filter "label=$LABEL=$ID"; }
# True only if Podman could be asked. A stopped container still counts.
gone() {
  local ids
  ids=$(own_id "$1") && [ -z "$ids" ]
}
remove() {
  local ids
  ids=$(own_id "$1")
  [ -z "$ids" ] || pod rm -f -t 0 "$ids" >/dev/null
}
# Never by force. Without --no-prune, Podman also removes untagged parents.
remove_image() {
  [ "$(pod image inspect -f "{{index .Labels \"$LABEL\"}}" "$1" 2>/dev/null)" = "$ID" ] || return 0
  pod rmi --no-prune "$1" >/dev/null
}

# --- Checks ------------------------------------------------------------------

free_bytes() {
  local graph home
  home=$(df -PB1 "$HOME_DIR" | awk 'NR == 2 { print $4 }')
  graph=$(df -PB1 "$(pod info -f '{{.Store.GraphRoot}}')" | awk 'NR == 2 { print $4 }')
  [ "$home" -lt "$graph" ] && echo "$home" || echo "$graph"
}

lab_bytes() {
  local total size image
  total=0
  [ ! -d "$LAB" ] || total=$(du -sB1 "$LAB" | cut -f1)
  for image in "${IMAGES[@]}"; do
    size=$(pod image inspect -f '{{.Size}}' "$image" 2>/dev/null) || size=0
    total=$((total + size))
  done
  echo "$total"
}

# guard BYTES: room for a step that can use up to BYTES more.
guard() {
  [ $(($(free_bytes) - $1)) -ge "$MIN_RUN" ] || die "this step could leave less than 20 GB of free disk space"
  [ $(($(lab_bytes) + $1)) -le "$MAX_LAB" ] || die "this step could use more than the lab's 6 GB of disk space"
}

check_host() {
  local tool ram
  [ "$(uname -sm)" = "Linux x86_64" ] || die "the lab needs Linux on x86-64"
  [ "$(id -u)" -ne 0 ] || die "do not run the lab as root"
  for tool in podman curl unzip jq sha256sum flock ip; do
    command -v "$tool" >/dev/null || die "missing program: $tool"
  done
  [ "$(pod info -f '{{.Host.Security.Rootless}}')" = true ] || die "Podman is not rootless"
  [ -r /dev/kvm ] && [ -w /dev/kvm ] || die "/dev/kvm is not usable"
  [ "$(free_bytes)" -ge "$MIN_START" ] || die "less than 25 GB of free disk space"
  ram=$(awk '/^MemAvailable:/ { print $2 }' /proc/meminfo)
  [ "$ram" -ge "$MIN_RAM_KB" ] || die "less than 5 GiB of available RAM"
  say "host: $(uname -m), podman $(pod info -f '{{.Version.Version}}'), $(($(free_bytes) / GB)) GB free disk, $((ram / 1024)) MiB available RAM"
}

# The directory must be exactly ours before anything in it is used or removed.
check_lab() {
  [ ! -L "$LAB" ] && [ -d "$LAB" ] || die "the lab directory is missing, or is not a real directory"
  [ "$(cd "$LAB" && pwd -P)" = "$LAB" ] || die "the lab directory is not at the expected path"
  [ ! -L "$MARKER" ] && [ -f "$MARKER" ] || die "the lab directory has no valid marker, so it is not touched"
  [ -z "$(find "$LAB" \( -type l -o ! -user "$(id -u)" \) -print -quit)" ] ||
    die "the lab directory holds a symlink or another user's file"
  [ "$(wc -l <"$MARKER")" -eq 1 ] || die "the marker is not valid"
  ID=$(sed -n 's/^leyline-chr-lab \([0-9a-f]\{32\}\)$/\1/p' "$MARKER")
  [ -n "$ID" ] || die "the marker is not valid"
}

# Prints the kind, names and lab id of every container, image and network,
# also of stopped containers and intermediate images. An object with several
# names has them all in one field, so it never matches one exact name.
# The lists are joined with &&, because set -e is off inside $(...).
inventory() {
  local row='def row(kind; key): [kind,
    ([(.Names // [] | join(",")), "untagged:" + .Id[:12]] | map(select(. != ""))[0]),
    .Labels[key] // ""] | @tsv;'
  pod ps -a --format json | jq -r --arg key "$LABEL" "$row"' (. // [])[] | row("container"; $key)' &&
    pod images -a --format json | jq -r --arg key "$LABEL" "$row"' (. // [])[] | row("image"; $key)' &&
    pod network ls --format json |
    jq -r --arg key "$LABEL" '(. // [])[] | ["network", .name, .labels[$key] // ""] | @tsv'
}

# From an inventory on stdin, prints what has this lab's id but is not exactly
# something the lab creates. Containers and images inherit labels from their
# image, so the id alone proves nothing. With "names", it also prints what uses
# our names or label key without this lab's id.
strangers() {
  awk -F '\t' -v id="$ID" -v names="${1:-}" \
    -v known=" $(printf 'container:%s ' "${CONTAINERS[@]}")$(printf 'image:%s ' "${IMAGES[@]}")" '
    id != "" && $3 == id { if (!index(known, " " $1 ":" $2 " ")) print $1, $2; next }
    names != "" && ($3 != "" || $2 ~ /(^|[\/,])leyline-lab-/) { print $1, $2 }'
}

check_clashes() {
  local objects clash
  objects=$(inventory) || die "could not list the containers, images and networks"
  clash=$(strangers names <<<"$objects") || die "could not check the containers, images and networks"
  [ -z "$clash" ] || die "another lab, a name clash or something the lab did not create, nothing was changed: ${clash//$'\n'/, }"
}

# Ids of the lab's own containers: an exact name and the label.
lab_containers() {
  pod ps -a --format json | jq -r --arg key "$LABEL" --arg id "$ID" '(. // [])[] |
    select(.Labels[$key] == $id and (.Names // [] | join(",") | IN($ARGS.positional[]))) | .Id' --args "${CONTAINERS[@]}"
}

lock() {
  exec 9<"$MARKER"
  flock -n 9 || die "another lab command is running"
}

open_lab() { check_lab; lock; check_clashes; }

report() {
  local code=$? left
  [ "$code" -ne 0 ] || return 0
  if [ -n "$ID" ]; then
    left=$(pod ps --filter "label=$LABEL=$ID" --format '{{.Names}}' | tr '\n' ' ')
    say "FAILED. Still running: ${left:-nothing}. The lab's files stay in its directory." >&2
  else
    say "FAILED. This command started nothing." >&2
  fi
}

# --- Files and images --------------------------------------------------------

init_lab() {
  if [ ! -e "$LAB" ] && [ ! -L "$LAB" ]; then
    check_clashes
    mkdir -m 700 "$LAB"
    echo "leyline-chr-lab $(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')" >"$MARKER"
  fi
  open_lab
  mkdir -p "$LAB/a" "$LAB/b" "$LAB/secrets" "$LAB/identity"
}

fetch_chr() {
  local zip=$LAB/chr.zip
  if [ ! -f "$zip" ]; then
    guard $((100 * 1000 * 1000))
    say "downloading CHR $CHR_VERSION"
    curl -fsS --proto '=https' --max-filesize "$CHR_SIZE" -o "$zip.part" "$CHR_URL" </dev/null
    mv "$zip.part" "$zip"
  fi
  [ "$(stat -c %s "$zip")" -eq "$CHR_SIZE" ] || die "chr.zip has the wrong size"
  echo "$CHR_SHA256  $zip" | sha256sum --check --status || die "chr.zip does not match MikroTik's SHA-256"
  # Exactly one entry, with the expected name and a sane size.
  [ "$(unzip -Z1 "$zip")" = "chr-$CHR_VERSION.img" ] || die "chr.zip has unexpected contents"
  [ "$(unzip -l "$zip" | awk 'END { print $1 }')" -le $((256 * 1024 * 1024)) ] || die "the image in chr.zip is too large"
}

pull_base() {
  if ! pod image exists "$BASE_IMAGE"; then
    touch "$LAB/base-image-pulled"
    pod pull -q "$BASE_IMAGE" >/dev/null
  fi
}

# An interrupted "podman build" can leave an unlabelled container behind.
# A named, labelled container that is then committed cannot.
build_image() {
  local image=$1 builder=leyline-lab-build
  shift
  remove "$builder"
  if pod image exists "$image"; then return 0; fi
  guard $((2 * GB))
  pull_base
  say "building $image"
  pod run --name "$builder" --label "$LABEL=$ID" --pull=never --log-driver none \
    --memory 1g --pids-limit 128 "$BASE_IMAGE" apk add --no-cache -q "$@" >/dev/null
  pod commit -q --change "LABEL $LABEL=$ID" "$builder" "$image" >/dev/null
  pod rm "$builder" >/dev/null
}

# --- Virtual machines --------------------------------------------------------

mac() { [ "$1" = a ] && echo 00:00:5e:00:53:0a || echo 00:00:5e:00:53:0b; }

in_disks() { # SITE COMMAND...: a short container that sees only this site's disks
  local site=$1
  shift
  pod run --rm --name "$(name "$site" disks)" --label "$LABEL=$ID" --pull=never \
    --network none --cap-drop all --security-opt no-new-privileges --read-only \
    --log-driver none --memory 256m --pids-limit 32 \
    -v "$LAB/$site:/disk:Z" -w /disk "$QEMU_IMAGE" "$@"
}

# start_vm CONTAINER SITE DISK PODMAN-NETWORK QEMU-NETDEV [QEMU-ARG...]
start_vm() {
  local container=$1 site=$2 disk=$3 network=$4 netdev=$5
  shift 5
  pod run -d --name "$container" --label "$LABEL=$ID" --pull=never --restart no \
    --network "$network" --device /dev/kvm \
    --cap-drop all --security-opt no-new-privileges --read-only \
    --tmpfs /run/lab:rw,size=1m,mode=0700 \
    --cpus 1 --memory 1g --memory-swap 1g --pids-limit 64 \
    --log-driver k8s-file --log-opt max-size=1mb \
    -v "$LAB/$site:/disk:Z" "$QEMU_IMAGE" \
    qemu-system-x86_64 -nodefaults -no-user-config -display none \
    -machine q35,accel=kvm -cpu host -smp 1 -m 768 \
    -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
    -drive "file=/disk/$disk,if=virtio,format=qcow2" \
    -netdev "$netdev" -device "virtio-net-pci,netdev=net0,mac=$(mac "$site")" \
    -qmp unix:/run/lab/qmp.sock,server=on,wait=off "$@" >/dev/null
}

# Sends JSON lines from stdin to a socket in a VM container. QEMU drops a
# client that closes its sending side, so socat must not do that.
to_socket() { pod_in exec -i "$1" socat -t 2 - "UNIX-CONNECT:/run/lab/$2.sock,shut-none"; }

# guest_agent CONTAINER: sends one request from stdin and prints its reply.
# The sync request comes first, so replies to older requests are dropped.
guest_agent() {
  local container=$1 sync=$RANDOM$RANDOM
  { printf '{"execute":"guest-sync","arguments":{"id":%s}}\n' "$sync"; cat; } |
    to_socket "$container" qga |
    jq -c --argjson id "$sync" -n '[inputs] | .[(map(.return == $id) | index(true) + 1):][0] // empty' 2>/dev/null
}

# guest_script CONTAINER: runs a RouterOS script from stdin through the guest
# agent and prints its output. The script can hold a secret: it only passes
# through pipes.
guest_script() {
  local container=$1 pid reply i
  pid=$(jq -cRs '{execute: "guest-exec", arguments: {"input-data": @base64, "capture-output": true}}' |
    guest_agent "$container" | jq -r '.return.pid // empty')
  [ -n "$pid" ] || return 1
  for ((i = 0; i < 20; i++)); do
    reply=$(echo "{\"execute\":\"guest-exec-status\",\"arguments\":{\"pid\":$pid}}" | guest_agent "$container")
    if [ "$(jq -r .return.exited <<<"$reply")" = true ]; then
      jq -r '.return["out-data"] // "" | @base64d' <<<"$reply" | tr -d '\r'
      [ "$(jq -r .return.exitcode <<<"$reply")" = 0 ]
      return
    fi
  done
  return 1
}

power_off() { # CONTAINER: a clean shutdown, so RouterOS writes its disk
  local i
  running "$1" || return 0
  printf '{"execute":"qmp_capabilities"}\n{"execute":"system_powerdown"}\n' | to_socket "$1" qmp >/dev/null || true
  for ((i = 0; i < 30; i++)); do
    running "$1" || return 0
    sleep 1
  done
  return 1
}

router_script() { # SITE: everything except the password, which is already set
  cat <<END
/system/identity/set name=lab-$1
/ip/dhcp-client/remove [find]
/ip/address/add address=$ROUTER/24 interface=ether1
/ip/ssh/set strong-crypto=yes host-key-type=ed25519
/ip/ssh/regenerate-host-key
/certificate/add name=www common-name=lab-$1 subject-alt-name=IP:$ROUTER key-usage=digital-signature,key-encipherment,key-cert-sign,tls-server
/certificate/sign www
/ip/service/set www-ssl certificate=www disabled=no
/ip/service/disable [find where !dynamic and name!="ssh" and name!="www-ssl"]
/tool/mac-server/set allowed-interface-list=none
/tool/mac-server/mac-winbox/set allowed-interface-list=none
/tool/mac-server/ping/set enabled=no
/ip/neighbor/discovery-settings/set discover-interface-list=none
/tool/bandwidth-server/set enabled=no
:put "tls=\$[/certificate/get www fingerprint]"
END
}

# The guest agent may not change passwords, so the first login happens on the
# serial console. Nothing records this console, and RouterOS shows only stars.
set_password() { # CONTAINER, with the new password on stdin
  local container=$1 password
  IFS= read -r password
  coproc SERIAL { command podman exec -i "$container" socat - UNIX-CONNECT:/run/lab/serial.sock,shut-none 9<&-; }
  local out=${SERIAL[0]} in=${SERIAL[1]} pid=$SERIAL_PID
  expect() { # TEXT SECONDS
    local seen="" char end=$((SECONDS + $2))
    while [ "$SECONDS" -lt "$end" ]; do
      if IFS= read -r -t 2 -n 1 -d '' -u "$out" char; then seen+=$char; fi
      [[ $seen != *"$1"* ]] || return 0
    done
    say "no '$1' on the serial console" >&2
    return 1
  }
  answer() { printf '%s\r' "$1" >&"$in"; }
  local ok=no
  # "+ct" turns off colours and terminal detection for this login.
  if answer "" && expect "Login: " 60 && answer "admin+ct" &&
    expect "Password: " 10 && answer "" &&
    expect "[Y/n]: " 20 && answer n &&
    expect "new password> " 20 && answer "$password" &&
    expect "repeat new password> " 10 && answer "$password" &&
    expect "Password changed" 10 && answer /quit; then ok=yes; fi
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  [ "$ok" = yes ]
}

# The first boot has no network: the router's port ends in an empty QEMU hub
# inside a container without a network. configured.qcow2 gets its name last, so
# an interrupted setup always starts again from the official image.
configure() {
  local site=$1 container dir=$LAB/$1 tls i
  container=$(name "$site" setup)
  [ ! -f "$dir/configured.qcow2" ] || return 0
  guard $((1 * GB))
  say "setting up lab-$site without a network"
  rm -f "${LAB:?}/${site:?}"/{base.img,base.img.part,work.qcow2,current.qcow2} \
    "${LAB:?}/identity/${site:?}".{ssh,tls}
  unzip -p "$LAB/chr.zip" "chr-$CHR_VERSION.img" >"$dir/base.img.part" </dev/null
  mv "$dir/base.img.part" "$dir/base.img"
  chmod 400 "$dir/base.img"
  head -c 18 /dev/urandom | base64 | tr '+/' 'Aa' >"$LAB/secrets/$site"
  in_disks "$site" qemu-img create -q -f qcow2 -b base.img -F raw work.qcow2

  start_vm "$container" "$site" work.qcow2 none hubport,id=net0,hubid=0 \
    -serial unix:/run/lab/serial.sock,server=on,wait=off -device virtio-serial \
    -chardev socket,path=/run/lab/qga.sock,server=on,wait=off,id=qga \
    -device virtserialport,chardev=qga,name=org.qemu.guest_agent.0
  for ((i = 0; i < 30; i++)); do
    [ -z "$(echo '{"execute":"guest-ping"}' | guest_agent "$container")" ] || break
  done
  set_password "$container" <"$LAB/secrets/$site" || die "could not set the password of lab-$site"
  tls=$(router_script "$site" | guest_script "$container" | sed -n 's/^tls=\([0-9a-f]\{64\}\)$/\1/p') ||
    die "could not configure lab-$site"
  [ -n "$tls" ] || die "lab-$site has no certificate"
  echo "$tls" >"$LAB/identity/$site.tls"
  power_off "$container" || die "lab-$site did not shut down"
  remove "$container"
  chmod 400 "$dir/work.qcow2"
  mv "$dir/work.qcow2" "$dir/configured.qcow2"
}

# --- Running routers ---------------------------------------------------------

in_client() { # SITE SHELL-SCRIPT [ARGUMENT...], with stdin
  local site=$1
  shift
  pod_in exec -i --user nobody "$(name "$site" client)" sh -c "$1" sh "${@:2}"
}

# ssh-keyscan also prints a comment line, which is not part of the key.
ssh_key() { in_client "$1" "ssh-keyscan -T 3 -t ed25519 $ROUTER 2>/dev/null | grep '^[^#]'" </dev/null || true; }
tls_fingerprint() {
  in_client "$1" "timeout 5 openssl s_client -connect $ROUTER:443 </dev/null 2>/dev/null |
    openssl x509 -noout -fingerprint -sha256" </dev/null 2>/dev/null |
    sed 's/.*=//; s/://g' | tr 'A-F' 'a-f' || true
}

start_router() { # SITE: needs a running client
  local site=$1 ssh="" tls="" begin=$SECONDS
  start_vm "$(name "$site" router)" "$site" current.qcow2 "container:$(name "$site" client)" \
    dgram,id=net0,local.type=inet,local.host=127.0.0.1,local.port=7001,remote.type=inet,remote.host=127.0.0.1,remote.port=7002
  while [ $((SECONDS - begin)) -lt 90 ]; do
    running "$(name "$site" router)" || die "QEMU stopped: $(pod logs "$(name "$site" router)" 2>&1 | tail -3)"
    ssh=$(ssh_key "$site")
    tls=$(tls_fingerprint "$site")
    if [ -n "$ssh" ] && [ -n "$tls" ]; then break; fi
    sleep 1
  done
  [ -n "$ssh" ] && [ -n "$tls" ] || die "lab-$site does not answer SSH and HTTPS"
  # RouterOS 7.24.7 does not show its SSH fingerprint, so the first key seen on
  # this router's own network is the recorded one.
  [ -f "$LAB/identity/$site.ssh" ] || echo "$ssh" >"$LAB/identity/$site.ssh"
  [ "$ssh" = "$(cat "$LAB/identity/$site.ssh")" ] || die "lab-$site has an unexpected SSH host key"
  [ "$tls" = "$(cat "$LAB/identity/$site.tls")" ] || die "lab-$site has an unexpected certificate"
  say "lab-$site answers SSH and HTTPS after $((SECONDS - begin)) s"
}

start_site() {
  local site=$1 client
  client=$(name "$site" client)
  if running "$client" && running "$(name "$site" wire)" && running "$(name "$site" router)"; then
    say "lab-$site is already running"
    return 0
  fi
  stop_site "$site"
  guard $((1 * GB))
  [ -f "$LAB/$site/current.qcow2" ] ||
    in_disks "$site" qemu-img create -q -f qcow2 -b configured.qcow2 -F qcow2 current.qcow2
  # The client owns a network namespace with no way out.
  pod run -d --name "$client" --label "$LABEL=$ID" --pull=never --restart no --network none \
    --sysctl net.ipv6.conf.all.disable_ipv6=1 --cap-drop all --security-opt no-new-privileges \
    --read-only --tmpfs /tmp:rw,size=1m,mode=1777 --memory 64m --pids-limit 32 \
    --log-driver none "$CLIENT_IMAGE" sleep infinity >/dev/null
  # The wire adds a virtual Ethernet pair to that namespace. The client uses
  # one end. socat carries the frames between the other end and QEMU, so no
  # TUN device is needed, which SELinux would refuse. The frames never cross
  # real hardware, so the kernel must fill in the checksums itself.
  pod run -d --name "$(name "$site" wire)" --label "$LABEL=$ID" --pull=never --restart no \
    --network "container:$client" --cap-drop all --cap-add NET_ADMIN,NET_RAW \
    --security-opt no-new-privileges --read-only --memory 64m --pids-limit 32 \
    --log-driver none "$QEMU_IMAGE" sh -ec "ip link add eth0 type veth peer name wire0
      ethtool -K eth0 tx off tso off gso off >/dev/null
      ip address add $CLIENT/24 dev eth0
      ip link set eth0 up
      ip link set wire0 up
      exec socat -b 2048 INTERFACE:wire0 UDP4-DATAGRAM:127.0.0.1:7001,bind=127.0.0.1:7002" >/dev/null
  start_router "$site"
}

stop_site() {
  local site=$1
  power_off "$(name "$site" router)" || say "WARNING: lab-$site did not shut down cleanly, stopping it by force" >&2
  remove "$(name "$site" router)"
  remove "$(name "$site" wire)"
  remove "$(name "$site" client)"
}

start_all() {
  local site
  for site in $SITES; do start_site "$site"; done
}

stop_all() {
  local site
  for site in $SITES; do stop_site "$site"; done
}

# Drops every change since the setup. start_site makes new, empty overlays.
reset_all() {
  local site
  for site in $SITES; do
    [ -f "$LAB/$site/configured.qcow2" ] || die "lab-$site is not set up, run up first"
  done
  stop_all
  for site in $SITES; do rm -f "${LAB:?}/${site:?}/current.qcow2"; done
  start_all
}

# Only one of the guest and the routers can run at a time. "up" removes a guest
# that an interrupted command left, and other commands refuse to start.
refuse_guest() { gone "$ROUTES_GUEST" || die "the guest may still be there, run down first"; }
refuse_routers() {
  local site part
  for site in $SITES; do
    for part in client wire router; do
      gone "$(name "$site" "$part")" || die "lab-$site may still be there, run down first"
    done
  done
}
# Routes mode has its own namespace owner and routers.
refuse_routes_mode() {
  local container
  for container in "$ROUTES_NET" "${ROUTES_ROUTERS[@]}"; do
    gone "$container" || die "routes mode may still be running, run down first"
  done
}
# The guest and the routers of routes mode keep nothing on disk that matters,
# so they are removed at once. The namespace owner goes last. Each router's
# temporary overlay goes with it.
stop_routes() {
  local container
  for container in "$ROUTES_GUEST" "${ROUTES_ROUTERS[@]}" "$ROUTES_NET"; do remove "$container"; done
  rm -f "${LAB:?}/a/routes.qcow2" "${LAB:?}/b/routes.qcow2"
}

remove_helpers() {
  local site
  remove leyline-lab-build
  remove "$ROUTES_BUILD"
  remove "$ROUTES_GUEST"
  for site in $SITES; do
    remove "$(name "$site" setup)"
    remove "$(name "$site" disks)"
  done
}

# --- Commands ----------------------------------------------------------------

cmd_preflight() {
  check_host
  if [ -e "$LAB" ] || [ -L "$LAB" ]; then check_lab; fi
  check_clashes
  say "preflight passed; $([ -n "$ID" ] && echo "this lab already exists" || echo "there is no lab yet")"
}

cmd_up() {
  local site
  check_host
  init_lab
  say "up: lab ${ID:0:8}, process $$"
  refuse_routes_mode
  remove_helpers
  fetch_chr
  build_image "$QEMU_IMAGE" "${QEMU_PACKAGES[@]}"
  build_image "$CLIENT_IMAGE" "${CLIENT_PACKAGES[@]}"
  for site in $SITES; do configure "$site"; done
  start_all
}

cmd_status() {
  local site state
  check_lab
  say "lab ${ID:0:8}: $(($(lab_bytes) / 1000000)) MB including images, $(($(free_bytes) / GB)) GB free"
  for site in $SITES; do
    state="not set up"
    if [ -f "$LAB/$site/configured.qcow2" ]; then state="set up"; fi
    say "lab-$site: $state"
  done
  # Everything with this lab's id, also what an interrupted command left.
  say "containers:"
  pod ps -a --filter "label=$LABEL=$ID" --format '  {{.Names}} {{.State}}'
  say "images:"
  pod images -a --filter "label=$LABEL=$ID" --format '  {{.Repository}}:{{.Tag}} {{.ID}}'
}

cmd_down() {
  check_lab
  lock
  stop_routes
  remove_helpers
  stop_all
  say "the lab is stopped and its disks are kept"
}

cmd_reset() {
  check_host
  open_lab
  refuse_routes_mode
  refuse_guest
  reset_all
}

# True if this lab pulled the base image and no other image or container uses
# it. It ignores what has this lab's id, so check for strangers first. If
# anything cannot be read, the base image stays.
base_is_ours() {
  local base layer list ids images containers
  [ -f "$LAB/base-image-pulled" ] && pod image exists "$BASE_IMAGE" || return 1
  base=$(pod image inspect "$BASE_IMAGE") || return 1
  [ "$(jq '.[0].RepoTags | length' <<<"$base")" -eq 0 ] || return 1
  layer=$(jq -r '.[0].RootFS.Layers[0]' <<<"$base")
  containers=$(pod ps -a --format json) || return 1
  [ "$(jq --arg base "$(jq -r '.[0].Id' <<<"$base")" --arg key "$LABEL" --arg id "$ID" \
    '[(. // [])[] | select(.ImageID == $base and .Labels[$key] != $id)] | length' <<<"$containers")" = 0 ] || return 1
  list=$(pod images -aq) || return 1
  mapfile -t ids < <(sort -u <<<"$list")
  images=$(pod image inspect "${ids[@]}") || return 1
  [ "$(jq --arg layer "$layer" --arg key "$LABEL" --arg id "$ID" \
    '[.[] | select(.RootFS.Layers[0] == $layer and .Labels[$key] != $id)] | length' <<<"$images")" = 1 ]
}

# From an inventory on stdin, prints the names of one kind with this lab's id.
labelled() { awk -F '\t' -v id="$ID" -v kind="$1" '$1 == kind && $3 == id { printf "%s ", $2 }'; }

cmd_destroy() {
  local entry object objects extra containers images base=no
  check_lab
  lock
  while IFS= read -r entry; do
    [[ $entry =~ ^(marker|base-image-pulled|chr\.zip(\.part)?|a|b|secrets|identity|[ab]/(base\.img(\.part)?|(work|configured|current|routes)\.qcow2)|secrets/[ab]|identity/[ab]\.(ssh|tls))$ ]] ||
      die "the lab directory holds a file that the lab did not create: $entry"
  done < <(find "$LAB" -mindepth 1 -printf '%P\n')
  objects=$(inventory) || die "could not list the containers, images and networks"
  extra=$(strangers <<<"$objects") || die "could not check the containers, images and networks"
  [ -z "$extra" ] || die "this lab's id is on something the lab did not create, nothing was changed: ${extra//$'\n'/, }"
  containers=$(labelled container <<<"$objects")
  images=$(labelled image <<<"$objects")
  if base_is_ours; then base=yes; fi
  say "lab ${ID:0:8}, to remove:"
  say "  containers: ${containers:-none}"
  say "  images: ${images:-none}"
  say "  base image pulled by the lab and used by nothing else: $base"
  say "  directory: leyline-lab in the home directory"
  if [ "${1:-}" != --yes ]; then
    say "nothing was removed, run destroy --yes to remove this"
    return 0
  fi
  for object in "${CONTAINERS[@]}"; do remove "$object"; done
  for object in "${IMAGES[@]}"; do remove_image "$object"; done
  [ "$base" = no ] || pod rmi --no-prune "$BASE_IMAGE" >/dev/null
  # Without the marker, nothing could tell whose leftovers these are.
  objects=$(inventory) || die "could not check what is left, so the directory is kept"
  extra=$(awk -F '\t' -v id="$ID" '$3 == id { print $1, $2 }' <<<"$objects")
  [ -z "$extra" ] || die "something still has this lab's id, so the directory is kept: ${extra//$'\n'/, }"
  # The marker goes last, so an interrupted destroy can run again. The check
  # above allows no other file with its name.
  find "${LAB:?}" -mindepth 1 -type f ! -name marker -delete
  find "${LAB:?}" -mindepth 1 -type d -empty -delete
  rm "${LAB:?}/marker"
  rmdir "${LAB:?}"
  say "the lab is removed"
}

main() {
  trap report EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 141' PIPE
  trap 'exit 143' TERM
  local command=$1
  shift
  "cmd_${command//-/_}" "$@"
}
