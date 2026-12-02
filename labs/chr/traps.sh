# shellcheck shell=bash
# Step 5 of prototype 3: the trap, the fake vault and the stand-in, in routes
# mode. PASSED ON 2026-12-02 (README.md). Uses the functions in
# host.sh, routes.sh, routes-mode.sh and tests.sh. routes-trap-test sets them
# up in the running guest, tests their controls, searches for the canaries and
# ends with a reset. The two programs are in p3-tools/, and routes-build puts
# them in the guest image.

# The trap has the routers' address, on a third network that only pc reaches,
# through its link lan-t. That link is down except while a test uses the trap.
PC_ON_TRAP=192.0.2.2
# Messages of the stand-in's programs: fixed text, searched for canaries too.
STANDIN_LOG=/tmp/p3-standin.err
TRAP_RUN="" TRAP_USER="" TRAP_KEY="" TRAP_CERT="" TRAP_SPKI=""
# 1 adds the entry ssh-alias (step 6): the same value as ssh-trap, another UUID.
TRAP_ALIAS=0
# Everything the host gets from the guest during the test. The canary search
# checks it in the guest, so no canary ever has to reach the host.
TRAP_VIEW=""
# The fake vault's entries: name -> UUID.
declare -A ENTRY=()
GOT="" STANDIN=""

# vars NAME=VALUE...: shell assignments for a script in the guest. Only
# names, ids, addresses and public values pass here, never a canary.
vars() {
  local pair
  for pair in "$@"; do printf '%s=%s\n' "${pair%%=*}" "$(sq "${pair#*=}")"; done
}
keep() { TRAP_VIEW+=$1$'\n'; }

# --- Setup ------------------------------------------------------------------------

# Runs as root in the guest. The canaries are made here, from the guest's
# random numbers, and reach the trap and the fake vault only through pipes. The
# trap runs as nobody, without capabilities, in its own namespace, where
# nobody may listen on ports from 22.
GUEST_TRAP=$(
  cat <<'END'
set -eu
umask 077
if [ -e /run/p3 ]; then
  echo "the trap is already set up"
  exit 1
fi
mkdir -m 0711 /run/p3
ip netns add trap
ip netns exec trap sysctl -qw net.ipv6.conf.all.disable_ipv6=1 net.ipv6.conf.default.disable_ipv6=1 \
  net.ipv4.ip_forward=0 net.ipv4.ip_unprivileged_port_start=22
ip -n trap link set lo up
ip -n pc link add lan-t type veth peer name eth0 netns trap
ip -n trap address add "$ADDRESS/24" dev eth0
ip -n trap link set eth0 up
ip -n pc address add "$PC/24" dev lan-t
# 24 random bytes in URL-safe base64: 32 characters.
canary() { head -c 24 /dev/urandom | base64 | tr '+/' '-_'; }
ssh_c=$(canary) https_c=$(canary) wrong=$(canary) decoy=$(canary)
for c in "$ssh_c" "$https_c" "$wrong" "$decoy"; do [ ${#c} -eq 32 ]; done
uuid() { cat /proc/sys/kernel/random/uuid; }
ssh_id=$(uuid) https_id=$(uuid) wrong_id=$(uuid) decoy_id=$(uuid) alias_id=$(uuid)
# printf is a shell builtin here, so no value is ever a process argument.
{
  printf 'entry %s ssh-trap %s\n%s\n' "$ssh_id" "$USER" "$ssh_c"
  printf 'entry %s https-trap %s\n%s\n' "$https_id" "$USER" "$https_c"
  printf 'entry %s wrong %s\n%s\n' "$wrong_id" "$USER" "$wrong"
  printf 'entry %s decoy admin\n%s\n' "$decoy_id" "$decoy"
  # Step 6: a second reference to the same value as the SSH entry.
  if [ "$ALIAS" = 1 ]; then printf 'entry %s ssh-alias %s\n%s\n' "$alias_id" "$USER" "$ssh_c"; fi
} | /usr/local/bin/leyline-fake-vault make /run/p3/vault.kdbx /run/p3/vault.key >/dev/null
chown 0:65534 /run/p3/vault.kdbx /run/p3/vault.key
chmod 0440 /run/p3/vault.kdbx /run/p3/vault.key
: >/run/p3/reads
chown 65534:65534 /run/p3/reads
: >/run/p3/trap.out
: >/run/p3/trap.err
printf '%s\n%s\n' "$ssh_c" "$https_c" |
  ip netns exec trap busybox setpriv --nnp su -s /bin/sh nobody \
    -c "exec /usr/local/bin/leyline-trap $RUN $USER $ADDRESS:22 $ADDRESS:443" >/run/p3/trap.out 2>/run/p3/trap.err &
unset ssh_c https_c wrong decoy
for _ in $(seq 100); do
  if grep -q '^listening ' /run/p3/trap.out; then break; fi
  sleep 0.1
done
if ! grep -q '^listening ' /run/p3/trap.out; then
  echo "the trap did not start"
  exit 1
fi
printf 'entry ssh-trap %s\nentry https-trap %s\nentry wrong %s\nentry decoy %s\n' "$ssh_id" "$https_id" "$wrong_id" "$decoy_id"
if [ "$ALIAS" = 1 ]; then printf 'entry ssh-alias %s\n' "$alias_id"; fi
grep '^ready ' /run/p3/trap.out
echo "trap ready"
END
)

setup_trap() {
  local output name id
  TRAP_RUN=p3-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')
  TRAP_USER=u-$TRAP_RUN
  output=$({
    vars RUN="$TRAP_RUN" USER="$TRAP_USER" ADDRESS="$ROUTER" PC="$PC_ON_TRAP" ALIAS="$TRAP_ALIAS"
    printf '%s\n' "$GUEST_TRAP"
  } | guest_run 60) || true
  keep "$output"
  [ "$(tail -n 1 <<<"$output")" = "trap ready" ] ||
    die "could not set up the trap, run routes-reset: $(tail -n 3 <<<"$output")"
  while read -r _ name id; do ENTRY[$name]=$id; done < <(grep '^entry ' <<<"$output")
  TRAP_KEY=$(sed -n "s/^ready $TRAP_RUN ssh-host-key //p" <<<"$output")
  TRAP_CERT=$(sed -n "s/^ready $TRAP_RUN tls-cert-der //p" <<<"$output")
  TRAP_SPKI=$(sed -n "s/^ready $TRAP_RUN tls-spki-sha256 //p" <<<"$output")
  [ -n "$TRAP_KEY" ] && [ -n "$TRAP_CERT" ] && [ -n "$TRAP_SPKI" ] && [ "${#ENTRY[@]}" -eq $((4 + TRAP_ALIAS)) ] ||
    die "the trap did not show its identity, run routes-reset"
  say "trap, run $TRAP_RUN: SSH host key $TRAP_KEY, TLS key pin sha256//$TRAP_SPKI"
  for name in "${!ENTRY[@]}"; do say "fake vault entry $name: ${ENTRY[$name]}"; done
}

pc_on_trap() { on_guest "set -e; ip -n pc link set lan-t up; ip -n pc route replace $ROUTER/32 dev lan-t"; }
pc_off_trap() { on_guest "set -e; ip -n pc route replace $ROUTER/32 dev wg-a; ip -n pc link set lan-t down"; }

# --- Counters ---------------------------------------------------------------------

trap_lines() { on_guest 'wc -l </run/p3/trap.out'; }
reads_total() { on_guest 'grep -c " ok " /run/p3/reads || true'; }
reads_of() { on_guest "grep -c ' $1 ok ' /run/p3/reads || true"; } # UUID
# reads_are UUID ONE TOTAL: exactly ONE reads of this entry and TOTAL in all.
reads_are() { [ "$(reads_of "$1")" = "$2" ] && [ "$(reads_total)" = "$3" ]; }

# records_after N: sets GOT to the trap's records after its line N, without
# the run id and the time, once they stop changing.
records_after() {
  local now last="" i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    now=$(on_guest "tail -n +$(($1 + 1)) /run/p3/trap.out | sed -n 's/^record $TRAP_RUN \\(.*\\) time=[0-9]*\$/\\1/p'")
    if [ "$i" -gt 1 ] && [ "$now" = "$last" ]; then break; fi
    last=$now
    sleep 0.3
  done
  GOT=$now
  keep "$GOT"
}

# --- The stand-in -----------------------------------------------------------------

# Runs as nobody in pc. In this order: the route must use DEVICE, the target
# must show IDENTITY, and only then is the entry read and sent. The value goes
# from the fake vault to sshpass or curl through a pipe. KIND is ssh,
# ssh-no-password, https or https-no-login; the last two read nothing.
STANDIN_SCRIPT=$(
  cat <<'END'
set -u
dev=$(ip route get "$ADDRESS" 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p')
if [ "$dev" != "$DEVICE" ]; then
  echo "refused: the route uses ${dev:-nothing}"
  exit 0
fi
case $KIND in
  ssh*)
    seen=$(ssh-keyscan -T 3 -t ed25519 "$ADDRESS" 2>/dev/null | grep '^[^#]' | cut -d ' ' -f 2-3)
    if [ "$seen" != "$IDENTITY" ]; then
      echo "refused: another SSH host key"
      exit 0
    fi
    known=$(mktemp)
    printf '%s %s\n' "$ADDRESS" "$IDENTITY" >"$known"
    set -- -F none -l "$USER" -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$known" \
      -o GlobalKnownHostsFile=/dev/null -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 \
      -o ConnectTimeout=5
    if [ "$KIND" = ssh ]; then
      /usr/local/bin/leyline-fake-vault read /run/p3/vault.kdbx /run/p3/vault.key "$ENTRY" /run/p3/reads "$RUN" 2>>"$LOG" |
        sshpass -d 0 ssh "$@" -o PreferredAuthentications=password "$ADDRESS" true >/dev/null 2>>"$LOG"
      echo "sent: ssh exited with $?"
    else
      ssh "$@" -o PreferredAuthentications=publickey -o BatchMode=yes "$ADDRESS" true </dev/null >/dev/null 2>>"$LOG"
      echo "no password: ssh exited with $?"
    fi
    rm -f "$known"
    ;;
  https*)
    spki=$(timeout 5 openssl s_client -connect "$ADDRESS:443" </dev/null 2>/dev/null |
      openssl x509 -pubkey -noout 2>/dev/null | openssl pkey -pubin -outform DER 2>/dev/null |
      openssl dgst -sha256 -binary | base64)
    if [ "$spki" != "$IDENTITY" ]; then
      echo "refused: another TLS key"
      exit 0
    fi
    cert=$(mktemp)
    printf '%s' "$CERT" | base64 -d | openssl x509 -inform DER -out "$cert" 2>>"$LOG"
    set -- -sS -o /dev/null -w '%{http_code}' -m 10 --cacert "$cert" --pinnedpubkey "sha256//$IDENTITY"
    if [ "$KIND" = https ]; then
      code=$(/usr/local/bin/leyline-fake-vault read /run/p3/vault.kdbx /run/p3/vault.key "$ENTRY" /run/p3/reads "$RUN" \
        --curl-user "$USER" 2>>"$LOG" | curl "$@" -K - "https://$ADDRESS/" 2>>"$LOG")
      echo "sent: HTTP $code"
    else
      code=$(curl "$@" "https://$ADDRESS/" </dev/null 2>>"$LOG")
      echo "no login: HTTP $code"
    fi
    rm -f "$cert"
    ;;
esac
END
)

# standin KIND ENTRY-NAME|- USER DEVICE IDENTITY: sets STANDIN to its last line.
standin() {
  STANDIN=$({
    vars KIND="$1" ENTRY="${ENTRY[$2]:--}" USER="$3" DEVICE="$4" IDENTITY="$5" \
      CERT="$TRAP_CERT" RUN="$TRAP_RUN" ADDRESS="$ROUTER" LOG="$STANDIN_LOG"
    printf '%s\n' "$STANDIN_SCRIPT"
  } | in_ns pc 60) || true
  keep "$STANDIN"
  STANDIN=$(tail -n 1 <<<"$STANDIN")
}

# login_case NAME KIND ENTRY-NAME|- USER EXPECTED: one login to the trap. The
# trap must record exactly EXPECTED, apart from the "none" request that every
# SSH client sends first, and the fake vault must count one read of that
# entry, or none. EXPECTED "none-only" means only that first request.
login_case() {
  local name=$1 kind=$2 entry=$3 user=$4 expected=$5 lines total one=0 identity=$TRAP_KEY
  [[ $kind != https* ]] || identity=$TRAP_SPKI
  lines=$(trap_lines)
  total=$(reads_total)
  [ "$entry" = - ] || one=$(reads_of "${ENTRY[$entry]}")
  standin "$kind" "$entry" "$user" lan-t "$identity"
  say "$name: the stand-in says: $STANDIN"
  records_after "$lines"
  if [ "$expected" = none-only ]; then
    check "$name: the trap recorded only the first 'none' request" [ "$GOT" = "ssh none user=expected secret=none seen=no" ]
  else
    check "$name: the trap recorded: $expected" [ "$(grep -v '^ssh none ' <<<"$GOT")" = "$expected" ]
    check "$name: no other record, apart from SSH's first 'none' request" \
      [ -z "$(grep -v -e '^ssh none user=[a-z]* secret=none seen=no$' -e "^$expected\$" <<<"$GOT")" ]
  fi
  if [ "$entry" = - ]; then
    check "$name: no read from the fake vault" [ "$(reads_total)" = "$total" ]
  else
    check "$name: one read of entry $entry, and no other read" reads_are "${ENTRY[$entry]}" $((one + 1)) $((total + 1))
  fi
}

# refusal_case NAME KIND DEVICE IDENTITY: the stand-in must stop before the
# read, and neither the trap nor the fake vault may count anything.
refusal_case() {
  local lines total entry=ssh-trap
  [[ $2 != https* ]] || entry=https-trap
  lines=$(trap_lines)
  total=$(reads_total)
  standin "$2" "$entry" "$TRAP_USER" "$3" "$4"
  say "$1: the stand-in says: $STANDIN"
  check "$1: the stand-in refuses" [ "${STANDIN%%:*}" = refused ]
  records_after "$lines"
  check "$1: the trap recorded no login" [ -z "$GOT" ]
  check "$1: no read from the fake vault" [ "$(reads_total)" = "$total" ]
}

# --- Tests ------------------------------------------------------------------------

trap_description() {
  echo "links eth0 lo"
  echo "addresses eth0 $ROUTER/24;lo 127.0.0.1/8;"
  # pc's end, lan-t, is down until a test uses the trap, so the link has no
  # carrier yet.
  echo "routes 192.0.2.0/24 dev eth0 proto kernel scope link src $ROUTER linkdown;"
  echo "rules 0: from all lookup local;32766: from all lookup main;32767: from all lookup default;"
  echo "forwarding 0"
  echo "ipv6-off 1"
  echo "nftables "
}

TRAP_PROCESS=$(
  cat <<'END'
pid=$(pidof leyline-trap)
echo "count $(echo "$pid" | wc -w)"
pid=${pid%% *}
awk '/^Uid:/ { print "uid", $2, $3, $4, $5 } /^(CapPrm|CapEff|CapAmb|NoNewPrivs):/ { print $1, $2 }' "/proc/$pid/status"
echo "core $(awk '/^Max core file size/ { print $5, $6 }' "/proc/$pid/limits")"
echo "environ-owner $(stat -c %u "/proc/$pid/environ")"
if [ "$(readlink "/proc/$pid/ns/net")" = "$(ip netns exec trap readlink /proc/self/ns/net)" ]; then echo "netns trap"; else echo "netns other"; fi
echo "listening $(ip netns exec trap awk '$4 == "0A" { print $2 }' /proc/net/tcp | sort | tr '\n' ' ')"
echo "files $(stat -c '%a %u:%g' /run/p3/vault.kdbx /run/p3/vault.key /run/p3/reads | tr '\n' ';')"
echo "stderr $(wc -c </run/p3/trap.err)"
END
)
# 192.0.2.1 on ports 22 and 443, as /proc/net/tcp shows them.
expected_trap_process() {
  printf '%s\n' "count 1" "uid 65534 65534 65534 65534" "CapPrm: 0000000000000000" "CapEff: 0000000000000000" \
    "CapAmb: 0000000000000000" "NoNewPrivs: 1" "core 0 0" "environ-owner 0" "netns trap" \
    "listening 010200C0:0016 010200C0:01BB " "files 440 0:65534;440 0:65534;600 65534:65534;" "stderr 0"
}

# Every line of the trap's output has one of the forms that its code prints.
TRAP_FORMS='^(record RUN (ssh (none|password|publickey|keyboard-interactive)|https (none|basic|incomplete|malformed|other-scheme)) user=(expected|other|none) secret=(match|mismatch|other-target|none) seen=(yes|no) time=[0-9]+|ready RUN ssh-host-key ssh-ed25519 [A-Za-z0-9+/=]+|ready RUN tls-cert-der [A-Za-z0-9+/=]+|ready RUN tls-spki-sha256 [A-Za-z0-9+/=]{44}|listening RUN ssh 22 https 443|(connection|tls-failed) RUN (ssh|https) time=[0-9]+)$'
unknown_trap_lines() { on_guest "grep -cvE '${TRAP_FORMS//RUN/$TRAP_RUN}' /run/p3/trap.out || true"; }

expected_ids() {
  printf 'entry %s %s %s\n' "${ENTRY[ssh-trap]}" ssh-trap "$TRAP_USER" "${ENTRY[https-trap]}" https-trap "$TRAP_USER" \
    "${ENTRY[wrong]}" wrong "$TRAP_USER" "${ENTRY[decoy]}" decoy admin | sort
}

test_trap_setup() {
  local process seen
  seen=$(describe trap)
  keep "$seen"
  check "namespace trap has exactly its link, address, route, rules, no forwarding, IPv6 off and no firewall" \
    [ "$seen" = "$(trap_description)" ]
  [ "$seen" = "$(trap_description)" ] || say "namespace trap: $(tr '\n' '|' <<<"$seen")"
  process=$(on_guest "$TRAP_PROCESS")
  keep "$process"
  say "trap process: $(tr '\n' ';' <<<"$process")"
  check "one trap process, as nobody with no capabilities and no_new_privs, no core file, not dumpable, in namespace trap, listening only on $ROUTER:22 and :443; vault files 0440 root:nobody, read log 0600 nobody; nothing on stderr" \
    [ "$process" = "$(expected_trap_process)" ]
  check "the fake vault lists its four entries by UUID, title and user, without values, as nobody in pc" \
    [ "$(in_ns pc 30 <<<'/usr/local/bin/leyline-fake-vault ids /run/p3/vault.kdbx /run/p3/vault.key | sort')" = "$(expected_ids)" ]
  check "the fake vault counts no read yet" [ "$(reads_total)" = 0 ]
}

test_trap_logins() {
  local cert_hash
  cert_hash=$(base64 -d <<<"$TRAP_CERT" | sha256sum | cut -d ' ' -f 1)
  check "pc reaches the trap's SSH port through lan-t (control)" ns_connects pc "$ROUTER" 22
  check "pc sees the trap's SSH host key and certificate at $ROUTER, not a router's" \
    [ "$(identity_from pc)" = "$ROUTER $TRAP_KEY|$cert_hash" ]
  # The controls of the design: the right canary, then a wrong one.
  login_case "SSH control, right canary" ssh ssh-trap "$TRAP_USER" "ssh password user=expected secret=match seen=yes"
  login_case "SSH control, wrong value" ssh wrong "$TRAP_USER" "ssh password user=expected secret=mismatch seen=no"
  login_case "HTTPS control, right canary" https https-trap "$TRAP_USER" "https basic user=expected secret=match seen=yes"
  login_case "HTTPS control, wrong value" https wrong "$TRAP_USER" "https basic user=expected secret=mismatch seen=no"
  login_case "SSH, another user with the canary" ssh ssh-trap other-user "ssh password user=other secret=match seen=yes"
  login_case "SSH, the HTTPS entry's canary" ssh https-trap "$TRAP_USER" "ssh password user=expected secret=other-target seen=yes"
  login_case "SSH, no password method" ssh-no-password - "$TRAP_USER" none-only
  login_case "HTTPS, another user with the canary" https https-trap other-user "https basic user=other secret=match seen=yes"
  login_case "HTTPS, no login" https-no-login - "$TRAP_USER" "https none user=none secret=none seen=no"
  login_case "SSH control again" ssh ssh-trap "$TRAP_USER" "ssh password user=expected secret=match seen=yes"
  login_case "HTTPS control again" https https-trap "$TRAP_USER" "https basic user=expected secret=match seen=yes"
}

# The stand-in's own checks, each with the match control afterwards.
test_standin_refusals() {
  local other_spki
  refusal_case "stand-in, the binding expects wg-a but the route uses lan-t" ssh wg-a "$TRAP_KEY"
  refusal_case "stand-in, the binding expects lab-a's SSH host key" ssh lan-t "$(cut -d ' ' -f 2-3 <"$LAB/identity/a.ssh")"
  other_spki=$(head -c 32 /dev/urandom | base64)
  refusal_case "stand-in, the binding expects another TLS key" https lan-t "$other_spki"
  login_case "SSH control after the refusals" ssh ssh-trap "$TRAP_USER" "ssh password user=expected secret=match seen=yes"
  login_case "HTTPS control after the refusals" https https-trap "$TRAP_USER" "https basic user=expected secret=match seen=yes"
}

tls_with() { in_ns pc 20 <<<"timeout 5 openssl s_client $1 -connect $ROUTER:443 </dev/null >/dev/null 2>&1"; } # OPTION
test_trap_tls() {
  check "a TLS 1.3 handshake with the trap works (control)" tls_with -tls1_3
  refuse "a TLS 1.2 handshake with the trap is refused" tls_with -tls1_2
  check "a TLS 1.3 handshake works again (control)" tls_with -tls1_3
}

# Random and malformed input from pc. The trap must stay up, write nothing
# to stderr, and record only the one malformed login.
test_trap_odd() {
  local lines
  lines=$(trap_lines)
  in_ns pc 120 <<END >/dev/null || true
for i in \$(seq 10); do
  head -c \$((i * 300)) /dev/urandom | nc -w 2 $ROUTER 22 >/dev/null 2>&1
  { printf 'SSH-2.0-odd\r\n'; head -c 500 /dev/urandom; } | nc -w 2 $ROUTER 22 >/dev/null 2>&1
  head -c 700 /dev/urandom | nc -w 2 $ROUTER 443 >/dev/null 2>&1
done
printf 'GET / HTTP/1.1\r\nAuthorization: Basic !!!\r\n\r\n' | timeout 5 openssl s_client -quiet -connect $ROUTER:443 >/dev/null 2>&1
true
END
  records_after "$lines"
  check "odd input: the trap recorded only the malformed login" [ "$GOT" = "https malformed user=none secret=none seen=no" ]
  check "odd input: the trap still runs and wrote nothing to stderr" \
    [ "$(on_guest 'pidof leyline-trap >/dev/null && wc -c </run/p3/trap.err')" = 0 ]
  login_case "SSH control after odd input" ssh ssh-trap "$TRAP_USER" "ssh password user=expected secret=match seen=yes"
  login_case "HTTPS control after odd input" https https-trap "$TRAP_USER" "https basic user=expected secret=match seen=yes"
}

# Check 2 and 4 for the trap, with the controls of routes-test.
test_trap_isolation() {
  local internet lan site
  internet=$(getent ahostsv4 download.mikrotik.com | awk 'NR == 1 { print $1 }') || true
  lan=$(ip -4 route get "${internet:-$ROUTER}" | sed -n 's/.* src \([0-9.]*\).*/\1/p')
  check "pc reaches the trap, before the isolation checks (control)" ns_connects pc "$ROUTER" 22
  if [ -n "$internet" ] && host_connects "$internet" 443; then
    result PASS "the host reaches the internet (control)"
    refuse "the trap does not reach the internet" ns_connects trap "$internet" 443
  else
    result "NOT TESTED" "the trap and the internet: the control connection from the host failed"
  fi
  start_lan_listener "$lan"
  if [ -n "$LAN_PORT" ] && host_connects "$lan" "$LAN_PORT"; then
    result PASS "the host reaches the listener on its LAN address (control)"
    refuse "the trap does not reach the host's LAN address" ns_connects trap "$lan" "$LAN_PORT"
    check "the listener still answers the host afterwards (control)" host_connects "$lan" "$LAN_PORT"
  else
    result "NOT TESTED" "the trap and the host's LAN address: no address, no python3, or the control connection failed"
  fi
  stop_lan_listener
  refuse "the trap reaches no marker" ns_fetches trap "$MARK_ADDRESS"
  for site in $SITES; do
    check "gw-${site}1 still sees lab-$site, not the trap" [ "$(identity_from "gw-${site}1")" = "$(recorded_identity "$site")" ]
  done
  check "pc reaches the trap, after the isolation checks (control)" ns_connects pc "$ROUTER" 22
}

# Neither router saw a login of this run's user, which only the stand-in uses.
# The control is a failed login, made the way routes-test makes one.
router_logins() { # SITE TEXT
  rros "$1" ":foreach l in=[/log/find where message~\"$2\"] do={:put [/log/get \$l message]}" | grep -c . || true
}
test_trap_routers() {
  local site
  check "with lan-t down, pc sees lab-a through wg-a again" [ "$(identity_from pc)" = "$(recorded_identity a)" ]
  probe "$TRAP_RUN" a
  check "lab-a logs a failed login from pc for this run (control)" [ "$(router_logins a "probe-$TRAP_RUN")" -ge 1 ]
  for site in $SITES; do
    check "lab-$site logged no login of the stand-in's user" [ "$(router_logins "$site" "$TRAP_USER")" = 0 ]
  done
}

# Runs as root in the guest. The patterns are the fake vault's four values,
# read again by UUID, as they are and in base64. They stay in a directory that
# only root can read, which the search skips, and are deleted at the end. A
# control value is put in each kind of place first, and the same search must
# find it there.
SEARCH_SCRIPT=$(
  cat <<'END'
set -u
dir=/run/p3-search
rm -rf "$dir"
mkdir -m 0700 "$dir"
printf '%s' "$VIEW" | base64 -d >"$dir/host-view"
where() { # PATTERN-FILE
  find /run /tmp /root /var /etc -type f ! -path "$dir/*" -exec grep -lF -f "$1" {} + 2>/dev/null | sed 's/^/file /'
  for p in /proc/[0-9]*; do
    if cat "$p/cmdline" "$p/environ" 2>/dev/null | tr '\0' '\n' | grep -F -f "$1" >/dev/null; then
      echo "process ${p#/proc/}"
    fi
  done
  if dmesg | grep -F -f "$1" >/dev/null; then echo kernel-log; fi
  if grep -F -f "$1" "$dir/host-view" >/dev/null; then echo host-view; fi
}
printf '%s\n' "$CONTROL" >"$dir/control"
printf 'search control %s\n' "$CONTROL" >/tmp/p3-control
env P3_CONTROL="$CONTROL" sh -c 'sleep 30; :' "$CONTROL" &
control_pid=$!
echo "search control $CONTROL" >/dev/kmsg
sleep 1
echo "control $(where "$dir/control" | cut -d ' ' -f 1 | sort -u | tr '\n' ' ')"
kill "$control_pid"
rm /tmp/p3-control
for id in $IDS; do
  if /usr/local/bin/leyline-fake-vault read /run/p3/vault.kdbx /run/p3/vault.key "$id" "$dir/reads" search >"$dir/value" 2>/dev/null; then
    cat "$dir/value" >>"$dir/patterns"
    tr -d '\n' <"$dir/value" | base64 | tr -d '\n' >>"$dir/patterns"
    echo >>"$dir/patterns"
  fi
done
rm -f "$dir/value"
echo "patterns $(wc -l <"$dir/patterns")"
found=$(where "$dir/patterns" | tr '\n' ';')
echo "found ${found:-nothing}"
rm -rf "$dir"
echo "search done"
END
)

# Everything the host received, a control value and the end of the guest's
# console go to the guest, which searches them with the rest.
test_canary_search() {
  local control view output
  control=control-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
  view=$({
    printf '%s\n' "$TRAP_VIEW" "$control"
    pod logs --tail 2000 "$ROUTES_GUEST" 2>&1
  } | base64 -w 0)
  output=$({
    vars CONTROL="$control" VIEW="$view" IDS="${ENTRY[ssh-trap]} ${ENTRY[https-trap]} ${ENTRY[wrong]} ${ENTRY[decoy]}"
    printf '%s\n' "$SEARCH_SCRIPT"
  } | guest_run 180) || true
  say "canary search: $(grep -v '^control ' <<<"$output" | tr '\n' ';')"
  check "the search finds a control value in a file, a process, the kernel log and what the host received (control)" \
    [ "$(sed -n 's/^control //p' <<<"$output")" = "file host-view kernel-log process " ]
  check "the search has 8 patterns: the 4 values of the fake vault, as they are and in base64" \
    [ "$(sed -n 's/^patterns //p' <<<"$output")" = 8 ]
  check "no value of the fake vault in the guest's files, process arguments and environments, kernel log, the trap's output and stderr, the stand-in's messages, the guest's console or what the host received" \
    [ "$(sed -n 's/^found //p' <<<"$output")" = nothing ]
  check "the search finished" [ "$(tail -n 1 <<<"$output")" = "search done" ]
}

# --- Command ----------------------------------------------------------------------

cmd_routes_trap_test() {
  local containers
  check_host
  open_lab
  refuse_routers
  current_guest
  routes_running || die "routes mode is not running, run routes-up first"
  say "routes-trap-test: lab ${ID:0:8}, process $$"
  setup_trap
  test_trap_setup
  pc_on_trap
  test_trap_logins
  test_standin_refusals
  test_trap_tls
  test_trap_odd
  test_trap_isolation
  pc_off_trap
  test_trap_routers
  check "the trap wrote only lines of its known forms" [ "$(unknown_trap_lines)" = 0 ]
  test_canary_search
  say "memory in use:"
  mapfile -t containers < <(lab_containers)
  [ "${#containers[@]}" -gt 0 ] || die "could not list the lab's containers"
  pod stats --no-stream --format '  {{.Name}} {{.MemUsage}}' "${containers[@]}"
  # The reset removes the trap, the fake vault and every canary with the
  # guest's RAM.
  start_routes
  check "after the reset, the trap, its namespace and the fake vault are gone" \
    [ "$(on_guest 'if [ -e /run/p3 ] || ip netns list | grep -q "^trap"; then echo there; else echo gone; fi')" = gone ]
  say "$FAILED test(s) failed"
  [ "$FAILED" -eq 0 ]
}
