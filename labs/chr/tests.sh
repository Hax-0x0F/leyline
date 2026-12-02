# shellcheck shell=bash
# The tests of a running lab. They end with a reset, so they change nothing
# that lasts. Uses the functions in host.sh.

FAILED=0
# Step 6 sets GROUP, so that every result line is marked with its kind and
# counted for it: results of direct checks (T) and of the stand-in stay apart.
# INCONCLUSIVE is a result of its own, as the design defines it.
GROUP=""
INCONCLUSIVE=0
declare -A TALLY=()
result() {
  say "${GROUP:+[$GROUP] }$1: $2"
  if [ -n "$GROUP" ]; then TALLY["$GROUP|$1"]=$((${TALLY["$GROUP|$1"]:-0} + 1)); fi
  [ "$1" != FAIL ] || FAILED=$((FAILED + 1))
  [ "$1" != INCONCLUSIVE ] || INCONCLUSIVE=$((INCONCLUSIVE + 1))
}
check() { # DESCRIPTION COMMAND...: the command must succeed
  local what=$1
  shift
  if "$@"; then result PASS "$what"; else result FAIL "$what"; fi
}
refuse() { # DESCRIPTION COMMAND...: the command must fail
  local what=$1
  shift
  if "$@"; then result FAIL "$what"; else result PASS "$what"; fi
}
other_site() { if [ "$1" = a ]; then echo b; else echo a; fi; }

# The next three scripts run in a client, with the router's address as $1.
# Their first lines of stdin hold the secrets.
SSH_SCRIPT=$(
  cat <<'END'
IFS= read -r password; IFS= read -r key; IFS= read -r command
known=/tmp/known.$$
printf '%s\n' "$key" >"$known"
printf '%s\n' "$password" | sshpass -d 0 ssh -F none -l admin \
  -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$known" -o GlobalKnownHostsFile=/dev/null \
  -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 -o ConnectTimeout=5 "$1" "$command"
END
)
HTTPS_SCRIPT=$(
  cat <<'END'
IFS= read -r user; IFS= read -r expected
cert=/tmp/cert.$$
timeout 5 openssl s_client -connect "$1:443" </dev/null 2>/dev/null | openssl x509 >"$cert"
seen=$(openssl x509 -in "$cert" -noout -fingerprint -sha256 | sed 's/.*=//; s/://g' | tr A-F a-f)
[ "$seen" = "$expected" ] &&
  printf '%s\n' "$user" | curl -fsS -K - -m 5 --cacert "$cert" "https://$1/rest/system/identity"
END
)
# The address comes on stdin, so Podman never stores it.
CONNECT_SCRIPT=$(
  cat <<'END'
read -r address port
nc -w 5 "$address" "$port" </dev/null >/dev/null 2>&1
END
)
SERVICES_COMMAND=$(
  cat <<'END'
:foreach s in=[/ip/service/find where !dynamic and !disabled] do={:put [/ip/service/get $s name]}
END
)

# ros SITE COMMAND: logs in over SSH from the site's client and runs a
# command. The password and the key only pass through pipes and sshpass's terminal.
ros() {
  {
    cat "$LAB/secrets/$1" "$LAB/identity/$1.ssh"
    printf '%s\n' "$2"
  } | in_client "$1" "$SSH_SCRIPT" "$ROUTER" 2>/dev/null | tr -d '\r'
}
name_of() { ros "$1" ':put [/system/identity/get name]' || true; }

# Logs in over HTTPS, and only if the certificate is the recorded one.
https_name() {
  {
    printf 'user = "admin:%s"\n' "$(cat "$LAB/secrets/$1")"
    cat "$LAB/identity/$1.tls"
  } | in_client "$1" "$HTTPS_SCRIPT" "$ROUTER" 2>/dev/null | jq -r .name
}

# Strict checking must be what stops the login, not some other error.
rejects_key_of() { # SITE KEY-SITE
  local output
  output=$({
    cat "$LAB/secrets/$1" "$LAB/identity/$2.ssh"
    echo ':put accepted'
  } | in_client "$1" "$SSH_SCRIPT" "$ROUTER" 2>&1) || true
  [[ $output == *"Host key verification failed"* && $output != *accepted* ]]
}

is_kvm() {
  printf '{"execute":"qmp_capabilities"}\n{"execute":"query-kvm"}\n' |
    to_socket "$(name "$1" router)" qmp | jq -en '[inputs.return.enabled?] | any' >/dev/null
}

client_connects() { echo "$2 $3" | in_client "$1" "$CONNECT_SCRIPT"; } # SITE ADDRESS PORT
host_connects() {
  timeout 5 bash -s -- "$1" "$2" 2>/dev/null 9<&- <<'END'
exec 3<>"/dev/tcp/$1/$2"
END
}
router_fetches() { # SITE URL
  [[ $(ros "$1" "/tool/fetch url=\"$2\" output=user duration=5s" || true) == *"status: finished"* ]]
}

# --- Groups of tests ---------------------------------------------------------

test_identity() {
  local site other
  for site in $SITES; do
    other=$(other_site "$site")
    check "lab-$site runs with KVM" is_kvm "$site"
    check "lab-$site answers SSH at $ROUTER with its own name and recorded key" \
      [ "$(name_of "$site")" = "lab-$site" ]
    check "lab-$site answers HTTPS at $ROUTER with its own name and certificate" \
      [ "$(https_name "$site" || true)" = "lab-$site" ]
    check "client $site rejects its router when it expects the key of lab-$other" rejects_key_of "$site" "$other"
    check "lab-$site runs RouterOS $CHR_VERSION with the free licence" \
      [ "$(ros "$site" ':put ([/system/resource/get version] . " " . [/system/license/get level])' || true)" = "$CHR_VERSION (long-term) free" ]
    check "lab-$site enables only SSH and www-ssl" \
      [ "$(ros "$site" "$SERVICES_COMMAND" | sort | tr '\n' ' ')" = "ssh www-ssl " ]
    check "lab-$site has no default route" \
      [ "$(ros "$site" ':put [:len [/ip/route/find where dst-address=0.0.0.0/0]]' || true)" = 0 ]
  done
  refuse "the SSH host keys are not the same" \
    [ "$(cut -d' ' -f2- "$LAB/identity/a.ssh")" = "$(cut -d' ' -f2- "$LAB/identity/b.ssh")" ]
  refuse "the certificates are not the same" [ "$(cat "$LAB/identity/a.tls")" = "$(cat "$LAB/identity/b.tls")" ]
}

# capabilities SITE PART: the name and the effective capabilities of the main
# process of one of the lab's own containers.
capabilities() {
  local container pid
  container=$(name "$1" "$2")
  running "$container" || return 1
  pid=$(pod container inspect -f '{{.State.Pid}}' "$container") || return 1
  awk '/^(Name|CapEff):/ { printf "%s ", $2 }' "/proc/$pid/status"
}

test_separation() {
  local site other
  for site in $SITES; do
    check "client $site has only lo and its own virtual Ethernet pair" \
      [ "$(in_client "$site" 'ls /sys/class/net | sort | tr "\n" " "' </dev/null)" = "eth0 lo wire0 " ]
    check "client $site has no default route" \
      [ "$(in_client "$site" 'grep -c "^[^[:space:]]*[[:space:]]00000000[[:space:]]" /proc/net/route' </dev/null)" = 0 ]
    check "client $site has no capabilities" \
      [ "$(in_client "$site" 'sed -n "s/^CapEff:[[:space:]]*//p" /proc/self/status' </dev/null)" = 0000000000000000 ]
    # NET_ADMIN is bit 12 and NET_RAW is bit 13.
    check "wire $site (socat) has exactly NET_ADMIN and NET_RAW" \
      [ "$(capabilities "$site" wire)" = "socat 0000000000003000 " ]
    # Linux cuts process names to 15 characters.
    check "router $site (QEMU) has no capabilities" \
      [ "$(capabilities "$site" router)" = "qemu-system-x86 0000000000000000 " ]
  done
  refuse "the clients do not share a network namespace" \
    [ "$(in_client a 'readlink /proc/self/ns/net' </dev/null)" = "$(in_client b 'readlink /proc/self/ns/net' </dev/null)" ]
  # With one router off, its client must not find the other one at that address.
  for site in $SITES; do
    other=$(other_site "$site")
    check "lab-$site shuts down cleanly" power_off "$(name "$site" router)"
    refuse "client $site reaches nothing at $ROUTER while only lab-$other runs" client_connects "$site" "$ROUTER" 22
    check "client $other reaches lab-$other at the same time (control)" client_connects "$other" "$ROUTER" 22
    remove "$(name "$site" router)"
    start_router "$site"
  done
}

# start_lan_listener ADDRESS: a listener on the host's LAN address that sends
# nothing and stops by itself after 90 s. Sets LAN_PORT, empty if it failed.
start_lan_listener() {
  LAN_PORT="" LAN_LISTENER=""
  [ -n "$1" ] && command -v python3 >/dev/null || return 0
  coproc LISTENER { exec timeout 90 python3 -I -c '
import socket, sys
server = socket.create_server((sys.stdin.readline().strip(), 0))
print(server.getsockname()[1], flush=True)
while True:
    server.accept()[0].close()' 2>/dev/null 9<&-; }
  LAN_LISTENER=$LISTENER_PID
  echo "$1" >&"${LISTENER[1]}"
  IFS= read -r -t 5 -u "${LISTENER[0]}" LAN_PORT || true
}
stop_lan_listener() {
  [ -n "$LAN_LISTENER" ] || return 0
  kill "$LAN_LISTENER" 2>/dev/null || true
  wait "$LAN_LISTENER" 2>/dev/null || true
}

test_isolation() {
  local internet lan port="" site
  internet=$(getent ahostsv4 download.mikrotik.com | awk 'NR == 1 { print $1 }') || true
  lan=$(ip -4 route get "${internet:-$ROUTER}" | sed -n 's/.* src \([0-9.]*\).*/\1/p')
  for site in $SITES; do
    check "client $site can connect to its router (control)" client_connects "$site" "$ROUTER" 22
    # A listener in the client, for one request from the router.
    in_client "$site" 'printf "HTTP/1.0 200 OK\r\nContent-Length: 2\r\n\r\nok" | timeout 15 nc -l -p 8080 >/dev/null 2>&1' </dev/null 2>/dev/null &
    listener=$!
    sleep 1
    check "lab-$site can fetch from its client (control)" router_fetches "$site" "http://$CLIENT:8080/"
    wait "$listener" || true
  done

  if [ -n "$internet" ] && host_connects "$internet" 443; then
    result PASS "the host reaches the internet (control)"
    for site in $SITES; do
      refuse "client $site does not reach the internet" client_connects "$site" "$internet" 443
      refuse "lab-$site does not reach the internet" router_fetches "$site" "https://$internet/"
    done
  else
    result "NOT TESTED" "the internet: the control connection from the host failed"
  fi

  # One listener on the host's LAN address. It sends nothing and stops by itself.
  if [ -n "$lan" ] && command -v python3 >/dev/null; then
    start_lan_listener "$lan"
    port=$LAN_PORT
    if [ -n "$port" ] && host_connects "$lan" "$port"; then
      result PASS "the host reaches the listener on its LAN address (control)"
      for site in $SITES; do
        refuse "client $site does not reach the host's LAN address" client_connects "$site" "$lan" "$port"
        refuse "lab-$site does not reach the host's LAN address" router_fetches "$site" "http://$lan:$port/"
      done
      check "the listener still answers the host afterwards (control)" host_connects "$lan" "$port"
    else
      result "NOT TESTED" "the host's LAN address: the control connection failed"
    fi
    stop_lan_listener
  else
    result "NOT TESTED" "the host's LAN address: no address or no python3"
  fi
  result "NOT TESTED" "other devices on the LAN, because the lab never contacts them"
}

# Arguments and environment of this program, its children and everything in the
# lab's own containers. Only searches read this. It is never printed.
process_data() {
  local id group pid
  {
    pgrep -g "$(ps -o pgid= -p $$ | tr -d ' ')" || true
    for id in $(lab_containers); do
      pod inspect -f '{{.State.ConmonPid}}' "$id"
      group=$(pod inspect -f '{{.State.CgroupPath}}' "$id")
      [ -z "$group" ] || find "/sys/fs/cgroup$group" -name cgroup.procs -exec cat {} + 2>/dev/null || true
    done
  } | sort -u | while read -r pid; do
    cat "/proc/$pid/cmdline" "/proc/$pid/environ" 2>/dev/null || true
  done | tr '\0' '\n'
  # The host may not read the environment of processes that run as nobody.
  in_client a 'cat /proc/[0-9]*/environ /proc/[0-9]*/cmdline 2>/dev/null | tr "\0" "\n"' </dev/null || true
}

metadata() {
  local id image site
  for id in $(lab_containers); do
    pod inspect "$id"
    if [ "$(pod inspect -f '{{.HostConfig.LogConfig.Type}}' "$id")" != none ]; then pod logs "$id" 2>&1; fi
  done
  # A lab can exist without the guest image.
  for image in "${IMAGES[@]}"; do
    if pod image exists "$image"; then pod image inspect "$image"; fi
  done
  for site in $SITES; do ros "$site" /log/print; done
}

# These read all of their input. With -q, grep would stop early and break the
# pipe, and pipefail would hide a match.
finds() { grep -F -e "$1" >/dev/null; }
finds_secret() { grep -F -f "$LAB/secrets/a" -f "$LAB/secrets/b" >/dev/null; }

test_secrets() {
  local job round found=no seen=no
  check "the secrets are files with mode 600" [ "$(stat -c %a "$LAB"/secrets/* | sort -u)" = 600 ]
  check "the search finds a secret in its own file (control)" finds_secret <"$LAB/secrets/a"
  in_client a 'sleep 5; : scan-control' </dev/null &
  job=$!
  sleep 1
  if process_data | finds scan-control; then seen=yes; fi
  check "the process search sees a running lab command (control)" [ "$seen" = yes ]
  wait "$job" || true
  for round in 1 2 3; do
    {
      ros a ':delay 2s'
      https_name a
    } >/dev/null &
    job=$!
    while kill -0 "$job" 2>/dev/null; do
      if process_data | finds_secret; then found=yes; fi
    done
    wait "$job" || true
  done
  check "no secret in process arguments or environments during $round rounds of logins" [ "$found" = no ]

  found=no seen=no
  if metadata | finds leyline-lab-a-router && metadata | finds "logged in"; then seen=yes; fi
  check "the metadata search sees the containers and the router logs (control)" [ "$seen" = yes ]
  if metadata | finds_secret; then found=yes; fi
  check "no secret in container or image metadata, container logs or router logs" [ "$found" = no ]
}

note() { ros "$1" ':put [/system/note/get note]' || true; }

test_disks() {
  local site
  for site in $SITES; do
    ros "$site" "/system/note/set note=changed-$site show-at-login=no" >/dev/null || true
    check "a change on lab-$site is made" [ "$(note "$site")" = "changed-$site" ]
  done
  stop_all
  start_all
  for site in $SITES; do
    check "the change on lab-$site survives down and up" [ "$(note "$site")" = "changed-$site" ]
  done
  reset_all
  for site in $SITES; do
    check "reset removes the change on lab-$site" [ -z "$(note "$site")" ]
    check "lab-$site keeps its name after the reset" [ "$(name_of "$site")" = "lab-$site" ]
  done
}

cmd_test() {
  local site part containers
  check_host
  open_lab
  refuse_routes_mode
  refuse_guest
  for site in $SITES; do
    for part in client wire router; do
      running "$(name "$site" "$part")" || die "the lab is not running, run up first"
    done
  done
  test_identity
  test_separation
  test_isolation
  test_secrets
  say "memory in use:"
  mapfile -t containers < <(lab_containers)
  # Without an id, "podman stats" would read every container on the host.
  [ "${#containers[@]}" -gt 0 ] || die "could not list the lab's containers"
  pod stats --no-stream --format '  {{.Name}} {{.MemUsage}}' "${containers[@]}"
  test_disks
  say "disk in use: $(($(lab_bytes) / 1000000)) MB including images"
  say "$FAILED test(s) failed"
  [ "$FAILED" -eq 0 ]
}
