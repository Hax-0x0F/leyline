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

# Starts routes mode from nothing. The guest keeps its state only in RAM, so a
# new start is also a reset.
start_routes() {
  stop_routes
  guard $((1 * GB))
  start_routes_net
  say "starting the guest without links"
  start_guest -nic none
}

routes_running() { running "$ROUTES_NET" && running "$ROUTES_GUEST"; }

# --- Checks -------------------------------------------------------------------

in_net() { pod_in exec -i --user nobody "$ROUTES_NET" sh -c "$1" </dev/null; } # SHELL-SCRIPT
in_guest_container() { pod_in exec -i --user nobody "$ROUTES_GUEST" sh -c "$1" </dev/null; }
on_guest() { guest_run "${2:-10}" <<<"$1"; } # SCRIPT [SECONDS]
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

test_routes_containers() {
  check "the namespace owner has only lo" [ "$(in_net 'ls /sys/class/net | tr "\n" " "')" = "lo " ]
  check "the namespace owner has no route at all" \
    [ "$(in_net 'grep -vc "^Iface" /proc/net/route')" = 0 ]
  check "the guest's container uses the namespace owner's namespace" \
    [ "$(in_net 'readlink /proc/self/ns/net')" = "$(in_guest_container 'readlink /proc/self/ns/net')" ]
  check "the namespace owner (sleep) has no capabilities" \
    [ "$(effective_caps "$ROUTES_NET")" = "sleep 0000000000000000 " ]
  check "the guest (QEMU) has no capabilities" \
    [ "$(effective_caps "$ROUTES_GUEST")" = "qemu-system-x86 0000000000000000 " ]
  # Memory, swap, processes, read-only root, added capabilities, published
  # ports, restart policy. Podman reports "no" for no restart policy.
  check "the namespace owner has its limits and no rights" \
    [ "$(settings "$ROUTES_NET")" = "67108864 67108864 16 true 0 0 no" ]
  check "the guest's container has its limits and no rights" \
    [ "$(settings "$ROUTES_GUEST")" = "1006632960 1006632960 64 true 0 0 no" ]
  check "the namespace owner has only Podman's usual /dev entries" \
    [ "$(in_net 'ls /dev | tr "\n" " "')" = "$PODMAN_DEV" ]
  check "the guest's container has only /dev/kvm in addition" \
    [ "$(in_guest_container 'ls /dev | grep -vx kvm | tr "\n" " "')|$(in_guest_container 'ls /dev | grep -cx kvm')" = "$PODMAN_DEV|1" ]
}

test_guest_alone() {
  local version=${KERNEL_PACKAGE#*=}
  version=${version%-r*}-${version##*-r}-virt
  check "the guest answers a request (control)" [ "$(on_guest 'echo control')" = control ]
  check "a failing request reports its exit code (control)" [ "$(code_of 'exit 3')" = 3 ]
  check "the guest runs kernel $version" [ "$(on_guest 'uname -r')" = "$version" ]
  check "the guest has only lo, so no network card" [ "$(on_guest 'cd /sys/class/net && echo *')" = lo ]
  check "the guest has IPv6 off" \
    [ "$(on_guest 'cat /proc/sys/net/ipv6/conf/all/disable_ipv6 /proc/sys/net/ipv6/conf/default/disable_ipv6 | tr "\n" " "')" = "1 1 " ]
  check "the guest forwards nothing" [ "$(on_guest 'cat /proc/sys/net/ipv4/ip_forward')" = 0 ]
  check "the guest has no file system on a disk" [ "$(on_guest "grep -c '^/dev/' /proc/mounts")" = 0 ]
  say "guest memory in KiB, total and available: $(on_guest "awk '/^MemTotal:/ { t = \$2 } /^MemAvailable:/ { a = \$2 } END { print t, a }' /proc/meminfo")"
}

# A file in the guest's RAM must be gone after a reset.
test_routes_reset() {
  check "a file is written in the guest" [ "$(on_guest 'echo changed >/run/leyline-change && cat /run/leyline-change')" = changed ]
  start_routes
  check "the file is gone after the reset" [ "$(on_guest 'test -e /run/leyline-change && echo there || echo gone')" = gone ]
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
  test_guest_alone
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
