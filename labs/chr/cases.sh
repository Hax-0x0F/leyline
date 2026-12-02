# shellcheck shell=bash
# Step 6 of prototype 3: the Linux WireGuard cases that need no core, in routes
# mode. Uses the functions in host.sh, routes.sh, routes-mode.sh, traps.sh and
# tests.sh. The guest image of step 5 had all it needed; R12's smallest extra
# right added one package to it (util-linux's setpriv), and nothing else.
#
# Three kinds of result are kept apart. Every result line is marked with its
# kind (GROUP in tests.sh) and counted for it:
#   T                             the kernel and the system tools, no stand-in
#   stand-in, before connecting   the stand-in's checks, in their planned order
#   stand-in, after approval      only the stand-in's own second check
# "common" holds the setup and the controls that belong to all of them.
#
# routes-cases runs the cases that need no long wait. routes-idle-cases runs R6
# and R7, which share one idle period of more than 10 minutes. Each ends with a
# reset, as the other test commands do.

KIND_T="T"
KIND_B="stand-in, before connecting"
KIND_A="stand-in, after approval"
KIND_C="common"
PHASE=""
APPROVAL_FILE=/run/p3/approvals/ap
LOCAL_ADDRESS=192.0.2.30

# The binding of the stand-in, and what it is asked to do now. A change to
# the account or the secret reference is a change to REQ_*.
BIND_KIND="" BIND_DEVICE="" BIND_PEER="" BIND_IDENT="" BIND_USER="" BIND_ENTRY=""
REQ_USER="" REQ_ENTRY="" PAUSE_LIST=""
# Where the secret must go, when it is sent: lab SITE with the gateway's
# address, or the trap with the record that its login must give.
EXPECT_KIND="" EXPECT_SITE="" EXPECT_GW="" EXPECT_RECORD=""
STANDIN_ALL=""
SNAP_TOTAL=0 SNAP_ENTRY=0 SNAP_LINES=0
declare -A PUBLIC=()

starts_with() { [[ $1 == "$2"* ]]; }
contains() { [[ $1 == *"$2"* ]]; }
now_utc() { date -u +%FT%TZ; }
stamp() { say "time: $(now_utc), monotonic $SECONDS s since the command started"; }
s6_user() { printf 's6-%s-%s' "$1" "$TRAP_RUN"; } # TAG: a user name that only one attempt uses
pubkey() { # NAME, as in /run/wg: gw-a1-wg0, pc-wg-a
  if [ -z "${PUBLIC[$1]:-}" ]; then PUBLIC[$1]=$(on_guest "wg pubkey </run/wg/$1.key"); fi
  printf '%s' "${PUBLIC[$1]}"
}
set_phase() {
  PHASE=$1
  if [ "$1" = before ]; then GROUP=$KIND_B; else GROUP=$KIND_A; fi
}

# --- The helper: public values of the peers, and nothing else ---------------------

# The helper's query. It runs only these two commands, never one that can
# print a private key:
#   wg show IF allowed-ips      wg show IF latest-handshakes
# R12 also runs it once as an ordinary user with CAP_NET_ADMIN alone.
GUEST_PEERS=$(
  cat <<'END'
echo "now $(date +%s)"
for i in $(wg show interfaces); do
  echo "iface $i"
  wg show "$i" allowed-ips | while read -r key cidrs; do
    for c in $cidrs; do [ "$c" = "(none)" ] || echo "allowed $i $key $c"; done
  done
  wg show "$i" latest-handshakes | while read -r key t; do echo "handshake $i $key $t"; done
done
END
)
# Runs in pc as root, for the stand-in. A request is one word on a FIFO that
# every user can write, and the answer comes on a FIFO that every user can
# read. It stays root: the FIFOs and the stand-in's cases are as in step 6, and
# R12 tests the smallest right on its own.
GUEST_HELPER=$(
  cat <<'END'
REQ=/run/p3/h-req
REP=/run/p3/h-rep
while :; do
  IFS= read -r request <"$REQ" || { sleep 0.2; continue; }
  {
    case $request in
      peers) sh /run/p3/peers.sh ;;
      *) echo "error unknown request" ;;
    esac
  } 2>&1 | timeout 5 sh -c "cat >$REP"
done
END
)

# Runs as root in the guest after setup_trap.
GUEST_CASES_HEAD=$(
  cat <<'END'
set -eu
for dir in approvals pause; do
  mkdir -m 0755 "/run/p3/$dir"
  chown 65534 "/run/p3/$dir"
done
mkfifo -m 0622 /run/p3/h-req
mkfifo -m 0644 /run/p3/h-rep
cat >/run/p3/peers.sh <<'PEERS'
END
)
GUEST_CASES_MID=$(
  cat <<'END'
PEERS
chmod 0644 /run/p3/peers.sh
cat >/run/p3/helper.sh <<'HELPER'
END
)
GUEST_CASES_TAIL=$(
  cat <<'END'
HELPER
ip netns exec pc setsid sh /run/p3/helper.sh </dev/null >/dev/null 2>&1 &
sleep 0.5
echo "cases ready"
END
)

setup_cases() {
  local output
  # shellcheck disable=SC2034 # read by setup_trap in traps.sh
  TRAP_ALIAS=1
  GROUP=$KIND_C
  setup_trap
  output=$({
    printf '%s\n' "$GUEST_CASES_HEAD" "$GUEST_PEERS" "$GUEST_CASES_MID" "$GUEST_HELPER" "$GUEST_CASES_TAIL"
  } | guest_run 30) || true
  keep "$output"
  [ "$(tail -n 1 <<<"$output")" = "cases ready" ] || die "could not set up the helper: $(tail -n 3 <<<"$output")"
  PAUSE_LIST=""
  check "one trap process, as nobody with no capabilities and no_new_privs, listening only on $ROUTER:22 and :443, and nothing on stderr" \
    [ "$(on_guest "$TRAP_PROCESS")" = "$(expected_trap_process)" ]
  check "the fake vault lists its five entries by UUID, without values, and counts no read yet" \
    [ "$(in_ns pc 30 <<<'/usr/local/bin/leyline-fake-vault ids /run/p3/vault.kdbx /run/p3/vault.key | sort')" = "$({ expected_ids; printf 'entry %s ssh-alias %s\n' "${ENTRY[ssh-alias]}" "$TRAP_USER"; } | sort)" ] && [ "$(reads_total)" = 0 ]
  say "helper started in pc, as root, and the fake vault has the entry ssh-alias: the same value as ssh-trap"
}

# --- Restarting the trap: a new SSH host key and a new certificate -------------------

# The canaries come back from the fake vault in a root shell, with a read log of
# their own, so the stand-in's read counts stay what they are. They go to the
# new trap through a pipe.
GUEST_RESTART=$(
  cat <<'END'
set -eu
umask 077
mkdir /run/p3-restart
old=$(pidof leyline-trap)
ssh_c=$(/usr/local/bin/leyline-fake-vault read /run/p3/vault.kdbx /run/p3/vault.key "$SSH_ID" /run/p3-restart/reads "$RUN")
https_c=$(/usr/local/bin/leyline-fake-vault read /run/p3/vault.kdbx /run/p3/vault.key "$HTTPS_ID" /run/p3-restart/reads "$RUN")
kill $old
for _ in $(seq 50); do
  if ! pidof leyline-trap >/dev/null; then break; fi
  sleep 0.1
done
if pidof leyline-trap >/dev/null; then echo "the old trap did not stop"; exit 1; fi
count=$(grep -c '^listening ' /run/p3/trap.out || true)
printf '%s\n%s\n' "$ssh_c" "$https_c" |
  ip netns exec trap busybox setpriv --nnp su -s /bin/sh nobody \
    -c "exec /usr/local/bin/leyline-trap $RUN $USER $ADDRESS:22 $ADDRESS:443" >>/run/p3/trap.out 2>>/run/p3/trap.err &
unset ssh_c https_c
for _ in $(seq 100); do
  if [ "$(grep -c '^listening ' /run/p3/trap.out || true)" -gt "$count" ]; then break; fi
  sleep 0.1
done
if [ "$(grep -c '^listening ' /run/p3/trap.out || true)" -le "$count" ]; then echo "the new trap did not start"; exit 1; fi
rm -rf /run/p3-restart
grep '^ready ' /run/p3/trap.out | tail -n 3
echo "trap restarted"
END
)

OLD_KEY="" OLD_SPKI=""
restart_trap() {
  local output
  OLD_KEY=$TRAP_KEY OLD_SPKI=$TRAP_SPKI
  output=$({
    vars RUN="$TRAP_RUN" USER="$TRAP_USER" ADDRESS="$ROUTER" SSH_ID="${ENTRY[ssh-trap]}" HTTPS_ID="${ENTRY[https-trap]}"
    printf '%s\n' "$GUEST_RESTART"
  } | guest_run 60) || true
  keep "$output"
  [ "$(tail -n 1 <<<"$output")" = "trap restarted" ] || die "could not restart the trap: $(tail -n 3 <<<"$output")"
  TRAP_KEY=$(sed -n "s/^ready $TRAP_RUN ssh-host-key //p" <<<"$output")
  TRAP_CERT=$(sed -n "s/^ready $TRAP_RUN tls-cert-der //p" <<<"$output")
  TRAP_SPKI=$(sed -n "s/^ready $TRAP_RUN tls-spki-sha256 //p" <<<"$output")
  [ -n "$TRAP_KEY" ] && [ -n "$TRAP_CERT" ] && [ -n "$TRAP_SPKI" ] || die "the new trap did not show its identity"
}

# --- The stand-in of step 6 -------------------------------------------------------

# Runs as nobody in pc. The order is: approval, binding, route, peer, identity,
# then the read, and only then the connection, where ssh and curl check the
# identity again on the same connection. PAUSE lists the pauses: 1 is after the
# checks and before the read and the connection, 2 is after the connection
# and before the login (SSH only). A pause waits for the test to remove it.
STANDIN6_SCRIPT=$(
  cat <<'STANDIN_END'
set -u
fields="$KIND|$B_DEVICE|$B_PEER|$B_IDENT|$B_USER|$B_ENTRY|$ADDRESS"
stop() {
  echo "$1"
  if [ -n "$APPROVAL" ]; then rm -f "$APPROVAL"; fi
  exit 0
}
pauses() { case " $PAUSE " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
pause() {
  pauses "$1" || return 0
  touch "/run/p3/pause/at-$1"
  n=0
  while [ ! -e "/run/p3/pause/go-$1" ] && [ "$n" -lt 300 ]; do sleep 0.1; n=$((n + 1)); done
}
cancelled=""
if [ -n "$APPROVAL" ]; then
  want=$(printf '%s' "$fields" | sha256sum | cut -d ' ' -f 1)
  if [ "$(cat "$APPROVAL" 2>/dev/null)" != "$want" ]; then
    echo "refused: there is no valid approval for this binding"
    exit 0
  fi
  cancelled="; the approval is cancelled"
fi
[ "$USER" = "$B_USER" ] || stop "ask: the account differs from the binding, a new binding is needed before the secret is read$cancelled"
[ "$ENTRY" = "$B_ENTRY" ] || stop "ask: the secret reference differs from the binding, a new binding is needed before either entry is read$cancelled"

dev=$(ip route get "$ADDRESS" 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p')
[ "$dev" = "$B_DEVICE" ] || stop "refused: the route uses ${dev:-nothing}, the binding expects $B_DEVICE$cancelled"

if [ "$B_PEER" != - ]; then
  reply=$({ printf 'peers\n' | timeout 3 sh -c 'cat >/run/p3/h-req'; } 2>/dev/null && timeout 6 cat /run/p3/h-rep 2>/dev/null)
  verdict=$(printf '%s\n' "$reply" | awk -v addr="$ADDRESS" -v dev="$B_DEVICE" '
    function num(s,  a) { split(s, a, "."); return ((a[1] * 256 + a[2]) * 256 + a[3]) * 256 + a[4] }
    function covers(cidr,  p, d) { split(cidr, p, "/"); d = 2 ^ (32 - p[2]); return int(num(p[1]) / d) == int(num(addr) / d) }
    function plen(cidr,  p) { split(cidr, p, "/"); return p[2] + 0 }
    $1 == "now" { now = $2 }
    $1 == "allowed" && covers($4) {
      if ($2 == dev) {
        if (plen($4) > best) { best = plen($4); key = $3; tie = 0 }
        else if (plen($4) == best && $3 != key) tie = 1
      } else other = other " " $2
    }
    $1 == "handshake" && $2 == dev { hs[$3] = $4 }
    END {
      if (key != "") {
        print "peer " key " " best
        print "handshake " (hs[key] + 0) " " now
        if (tie) print "conflict"
      }
      if (other != "") print "overlap" other
    }')
  peer=$(printf '%s\n' "$verdict" | sed -n 's/^peer \([^ ]*\) .*/\1/p')
  [ -n "$peer" ] || stop "refused: no peer of $B_DEVICE has $ADDRESS, or the peers cannot be read$cancelled"
  if printf '%s\n' "$verdict" | grep -q '^conflict'; then stop "refused: conflict: two peers of $B_DEVICE have the same range for $ADDRESS$cancelled"; fi
  [ "$peer" = "$B_PEER" ] || stop "refused: another peer: expected $B_PEER, found $peer$cancelled"
  overlap=$(printf '%s\n' "$verdict" | sed -n 's/^overlap //p')
  [ -z "$overlap" ] || echo "warning: the range is also on $overlap, and the route chooses $B_DEVICE"
  set -- $(printf '%s\n' "$verdict" | sed -n 's/^handshake //p')
  if [ "${1:-0}" = 0 ]; then
    echo "warning: no handshake yet with this peer, so the peer is not confirmed by one"
  else
    age=$((${2:-0} - $1))
    echo "info: the last handshake was $age s ago"
    [ "$age" -le 180 ] || echo "warning: the last handshake was $age s ago"
  fi
fi

case $KIND in
  ssh)
    seen=$(ssh-keyscan -T 3 -t ed25519 "$ADDRESS" 2>/dev/null | grep '^[^#]' | cut -d ' ' -f 2-3)
    [ -n "$seen" ] || stop "refused: no SSH host key was shown$cancelled"
    [ "$seen" = "$B_IDENT" ] || stop "refused: another SSH host key$cancelled"
    ;;
  https)
    spki=$(timeout 5 openssl s_client -connect "$ADDRESS:443" </dev/null 2>/dev/null |
      openssl x509 -pubkey -noout 2>/dev/null | openssl pkey -pubin -outform DER 2>/dev/null |
      openssl dgst -sha256 -binary | base64)
    [ -n "$spki" ] || stop "refused: no TLS key was shown$cancelled"
    [ "$spki" = "$B_IDENT" ] || stop "refused: another TLS key$cancelled"
    ;;
esac
echo "checked: route, peer and identity"
pause 1

dir=$(mktemp -d)
case $KIND in
  ssh)
    printf '%s %s\n' "$ADDRESS" "$B_IDENT" >"$dir/hosts"
    set -- -F none -l "$USER" -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$dir/hosts" \
      -o GlobalKnownHostsFile=/dev/null -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 \
      -o ConnectTimeout=5 -o PreferredAuthentications=password
    if pauses 2; then
      # The relay connects at once and holds back what ssh sends, so the
      # pause comes after connect() and before the login.
      cat >"$dir/relay.sh" <<'RELAY'
dir=$(dirname "$0")
mkfifo "$dir/f"
exec 3<>"$dir/f"
nc -w 20 "$1" "$2" <&3 &
ncpid=$!
n=0
while [ "$n" -lt 50 ]; do
  if netstat -tn 2>/dev/null | grep -q " $1:$2 .*ESTABLISHED"; then break; fi
  sleep 0.1
  n=$((n + 1))
done
touch /run/p3/pause/at-2
n=0
while [ ! -e /run/p3/pause/go-2 ] && [ "$n" -lt 300 ]; do sleep 0.1; n=$((n + 1)); done
cat >&3
kill "$ncpid" 2>/dev/null
RELAY
      set -- "$@" -o "ProxyCommand=sh $dir/relay.sh %h %p"
    fi
    /usr/local/bin/leyline-fake-vault read /run/p3/vault.kdbx /run/p3/vault.key "$ENTRY" /run/p3/reads "$RUN" 2>>"$LOG" |
      sshpass -d 0 timeout 25 ssh "$@" "$ADDRESS" true >/dev/null 2>>"$LOG"
    echo "sent: ssh exited with $?"
    ;;
  https)
    printf '%s' "$CERT" | base64 -d | openssl x509 -inform DER -out "$dir/cert" 2>>"$LOG"
    code=$(/usr/local/bin/leyline-fake-vault read /run/p3/vault.kdbx /run/p3/vault.key "$ENTRY" /run/p3/reads "$RUN" \
      --curl-user "$USER" 2>>"$LOG" | curl -sS -o /dev/null -w '%{http_code}' -m 10 --cacert "$dir/cert" \
      --pinnedpubkey "sha256//$B_IDENT" -K - "https://$ADDRESS/" 2>>"$LOG")
    echo "sent: HTTP $code"
    ;;
esac
rm -rf "$dir"
if [ -n "$APPROVAL" ]; then rm -f "$APPROVAL"; fi
STANDIN_END
)

stand_vars() {
  local approval=""
  [ "$PHASE" != after ] || approval=$APPROVAL_FILE
  vars KIND="$BIND_KIND" B_DEVICE="$BIND_DEVICE" B_PEER="$BIND_PEER" B_IDENT="$BIND_IDENT" B_USER="$BIND_USER" \
    B_ENTRY="${ENTRY[$BIND_ENTRY]}" USER="$REQ_USER" ENTRY="${ENTRY[$REQ_ENTRY]}" CERT="$TRAP_CERT" RUN="$TRAP_RUN" \
    ADDRESS="$ROUTER" LOG="$STANDIN_LOG" APPROVAL="$approval" PAUSE="$PAUSE_LIST"
}

# standin6: runs it to its end, with the binding and the request above. STANDIN_ALL
# is all of its lines, STANDIN the last.
standin6() {
  standin6_start
  standin6_end
}

# With pauses: starts it in the background, as nobody, so that the test can
# change something at each pause. standin6_end waits for its end.
standin6_start() {
  {
    echo "cat >/run/p3/s6.sh <<'LEYLINE_S6'"
    stand_vars
    printf '%s\n' "$STANDIN6_SCRIPT"
    echo "LEYLINE_S6"
    cat <<'END' | sed "s|LOG_FILE|$STANDIN_LOG|"
chmod 644 /run/p3/s6.sh
rm -f LOG_FILE
rm -rf /run/p3/pause
mkdir -m 0755 /run/p3/pause
chown 65534 /run/p3/pause
: >/run/p3/s6.out
chown 65534 /run/p3/s6.out
ip netns exec pc setsid busybox setpriv --nnp su -s /bin/sh nobody \
  -c 'sh /run/p3/s6.sh >>/run/p3/s6.out 2>&1; echo finished >>/run/p3/s6.out' </dev/null >/dev/null 2>&1 &
echo started
END
  } | guest_run 20 >/dev/null || true
}
at_pause() { on_guest "for i in \$(seq 300); do [ -e /run/p3/pause/at-$1 ] && exit 0; sleep 0.1; done; exit 1" 40; }
go_pause() { on_guest "touch /run/p3/pause/go-$1"; }
standin6_end() {
  # shellcheck disable=SC2016 # expanded in the guest
  STANDIN_ALL=$(on_guest 'for i in $(seq 600); do grep -q "^finished" /run/p3/s6.out && break; sleep 0.1; done; sed "/^finished/d" /run/p3/s6.out' 90) || true
  keep "$STANDIN_ALL"
  STANDIN=$(tail -n 1 <<<"$STANDIN_ALL")
}

approve() {
  [ "$PHASE" = after ] || return 0
  local hash
  hash=$(printf '%s' "$BIND_KIND|$BIND_DEVICE|$BIND_PEER|$BIND_IDENT|$BIND_USER|${ENTRY[$BIND_ENTRY]}|$ROUTER" | sha256sum | cut -d ' ' -f 1)
  on_guest "printf '%s' $hash >$APPROVAL_FILE; chown 65534 $APPROVAL_FILE; chmod 600 $APPROVAL_FILE"
}
approval_exists() { [ "$(on_guest "test -e $APPROVAL_FILE && echo yes || echo no")" = yes ]; }

# --- Evidence ---------------------------------------------------------------------

# The sources of the router's log lines about a user name.
user_sources() { # SITE USER
  rros "$1" ":foreach l in=[/log/find where message~\"$2\"] do={:put [/log/get \$l message]}" |
    sed -n 's/.* from \([0-9.]*\) via ssh.*/\1/p' | sort -u | tr '\n' ' '
}
# The router's log lines about a user name, for a failed check.
user_lines() { # SITE USER
  rros "$1" ":foreach l in=[/log/find where message~\"$2\"] do={:put [/log/get \$l message]}" | head -n 5 | tr '\n' '|'
}
snap() { # ENTRY-NAME: the counters that a refusal must leave alone
  SNAP_TOTAL=$(reads_total)
  SNAP_ENTRY=$(reads_of "${ENTRY[$1]}")
  SNAP_LINES=$(trap_lines)
}
wrong_site() { other_site "$EXPECT_SITE"; }

# The stand-in sent the secret, and it reached the intended device.
expect_sent() { # LABEL USER
  local label=$1 user=$2
  check "$label: the stand-in sent the secret ($STANDIN)" starts_with "$STANDIN" "sent:"
  check "$label: the fake vault counted one read of $REQ_ENTRY" reads_are "${ENTRY[$REQ_ENTRY]}" $((SNAP_ENTRY + 1)) $((SNAP_TOTAL + 1))
  records_after "$SNAP_LINES"
  if [ "$EXPECT_KIND" = lab ]; then
    check "$label: lab-$EXPECT_SITE logged the login of $user only from $EXPECT_GW" \
      [ "$(user_sources "$EXPECT_SITE" "$user")" = "$EXPECT_GW " ]
    check "$label: the other router and the trap saw nothing" \
      [ "$(user_sources "$(wrong_site)" "$user")$(grep -v '^ssh none ' <<<"$GOT")" = "" ]
  else
    check "$label: the trap recorded: $EXPECT_RECORD" [ "$(grep -v '^ssh none ' <<<"$GOT")" = "$EXPECT_RECORD" ]
  fi
}

# The stand-in stopped for this reason, before the read, and nothing was sent
# to any device. The wrong target is shown to be reachable by the caller.
expect_stopped() { # LABEL USER REASON
  local label=$1 user=$2 reason=$3 site sources
  check "$label: the stand-in stops with: $reason" starts_with "$STANDIN" "$reason"
  say "$label: the stand-in said: $(tr '\n' '|' <<<"$STANDIN_ALL")"
  check "$label: the fake vault counted no read" [ "$(reads_total)" = "$SNAP_TOTAL" ]
  records_after "$SNAP_LINES"
  check "$label: the trap recorded no login" [ -z "$GOT" ]
  for site in $SITES; do
    sources=$(user_sources "$site" "$user")
    check "$label: lab-$site logged no login of $user" [ -z "$sources" ]
    [ -z "$sources" ] || say "$label: lab-$site's log lines about $user: $(user_lines "$site" "$user")"
  done
  if [ "$PHASE" = after ]; then
    refuse "$label: the approval is gone, used or cancelled" approval_exists
  fi
}

# The positive control of a case: the unchanged binding sends the secret to
# the intended device.
control() { # LABEL TAG: returns 1 if the control failed
  local label=$1 user
  if [ "$EXPECT_KIND" = lab ]; then
    user=$(s6_user "$2")
    BIND_USER=$user REQ_USER=$user
  else
    user=$REQ_USER
  fi
  snap "$REQ_ENTRY"
  approve
  standin6
  if ! starts_with "$STANDIN" "sent:"; then
    result INCONCLUSIVE "$label: the control did not send ($(tr '\n' '|' <<<"$STANDIN_ALL")), so the case is inconclusive"
    return 1
  fi
  expect_sent "$label" "$user"
}

# A change after the binding, then the stand-in must stop. TRIGGER and UNDO
# are functions, REACH is a function that shows that the change is active and
# that the wrong target is reachable.
refusal() { # LABEL TAG TRIGGER UNDO REASON REACH
  local label=$1 user
  user=$(s6_user "$2")
  if [ "$EXPECT_KIND" = lab ]; then BIND_USER=$user REQ_USER=$user; fi
  snap "$REQ_ENTRY"
  approve
  "$3"
  if ! "$6"; then
    result INCONCLUSIVE "$label: the change is not active, or the wrong target is not reachable, so the case is inconclusive"
    "$4"
    return 1
  fi
  result PASS "$label: the change is active and the wrong target is reachable (control)"
  standin6
  expect_stopped "$label" "$user" "$5"
  "$4"
}

# --- Binding helpers ----------------------------------------------------------------

recorded_ssh_identity() { cut -d ' ' -f 2-3 <"$LAB/identity/$1.ssh"; } # SITE
# lab-a through wg-a and gw-a1, with the decoy entry. The user is set per attempt.
bind_lab_a() {
  BIND_KIND=ssh BIND_DEVICE=wg-a BIND_PEER=$(pubkey gw-a1-wg0) BIND_IDENT=$(recorded_ssh_identity a)
  BIND_ENTRY=decoy REQ_ENTRY=decoy
  EXPECT_KIND=lab EXPECT_SITE=a EXPECT_GW=$(ns_address gw-a1)
  BIND_USER=$(s6_user bind) REQ_USER=$BIND_USER
}
bind_trap_ssh() {
  BIND_KIND=ssh BIND_DEVICE=lan-t BIND_PEER=- BIND_IDENT=$TRAP_KEY BIND_USER=$TRAP_USER BIND_ENTRY=ssh-trap
  REQ_USER=$TRAP_USER REQ_ENTRY=ssh-trap
  EXPECT_KIND=trap EXPECT_RECORD="ssh password user=expected secret=match seen=yes"
}
bind_trap_https() {
  BIND_KIND=https BIND_DEVICE=lan-t BIND_PEER=- BIND_IDENT=$TRAP_SPKI BIND_USER=$TRAP_USER BIND_ENTRY=https-trap
  REQ_USER=$TRAP_USER REQ_ENTRY=https-trap
  EXPECT_KIND=trap EXPECT_RECORD="https basic user=expected secret=match seen=yes"
}

# --- Changes and what shows them -----------------------------------------------------

pc_unprefer() { on_guest "while ip -n pc route del $ROUTER/32 2>/dev/null; do :; done; ip -n pc route add $ROUTER/32 dev wg-a"; }
reach_lab() { [ "$(identity_from pc)" = "$(recorded_identity "$1")" ]; } # SITE
reach_trap() { [ "$(identity_from pc)" = "$ROUTER $TRAP_KEY|$(base64 -d <<<"$TRAP_CERT" | sha256sum | cut -d ' ' -f 1)" ]; }
reach_lab_a() { reach_lab a; }
back_on_a1() { range_on gw-a1 && reach_lab a; }
reach_lab_b() { reach_lab b; }

trig_route_b() { pc_route wg-b; }
undo_route() { pc_route wg-a; }
trig_route_trap() { pc_on_trap; }
undo_route_trap() { pc_off_trap; }
trig_peer_a2() { choose_peer gw-a2; }
undo_peer() { choose_peer gw-a1; }
# The peer, not only the route: lab-a still answers, through gw-a2.
reach_via_a2() { range_on gw-a2 && reach_lab a; }
trig_slash32() { on_guest "ip netns exec pc wg set wg-a peer $(pubkey gw-a2-wg0) allowed-ips 203.0.113.3/32,$ROUTER/32"; }
undo_slash32() { on_guest "ip netns exec pc wg set wg-a peer $(pubkey gw-a2-wg0) allowed-ips 203.0.113.3/32"; }
reach_slash32() { [ "$(on_guest "ip netns exec pc wg show wg-a allowed-ips | grep -F $ROUTER/32 | cut -f 1")" = "$(pubkey gw-a2-wg0)" ] && reach_lab a; }

# R2: wg-a gets lab-b's peer, with the site's range.
trig_peer_b1() {
  on_guest "set -e
ip netns exec gw-b1 wg set wg0 peer $(pubkey pc-wg-a) allowed-ips 203.0.113.1/32
ip -n gw-b1 route replace 203.0.113.1/32 dev wg0
ip netns exec pc wg set wg-a peer $(pubkey gw-b1-wg0) endpoint 127.0.0.1:51821 allowed-ips 192.0.2.0/24"
}
undo_peer_b1() {
  on_guest "ip netns exec pc wg set wg-a peer $(pubkey gw-b1-wg0) remove
ip netns exec gw-b1 wg set wg0 peer $(pubkey pc-wg-a) remove
ip -n gw-b1 route del 203.0.113.1/32 dev wg0 2>/dev/null; true"
  choose_peer gw-a1
}
reach_peer_b1() {
  [ "$(on_guest "ip netns exec pc wg show wg-a allowed-ips | grep -F 192.0.2.0/24 | cut -f 1")" = "$(pubkey gw-b1-wg0)" ] && reach_lab b
}

# R5: the same range on two peers of one interface.
trig_dup_range() { on_guest "ip netns exec pc wg set wg-a peer $(pubkey gw-a2-wg0) allowed-ips 203.0.113.3/32,192.0.2.0/24"; }
undo_dup_range() { choose_peer gw-a1; }
# R5: the same range on two interfaces. The allowed addresses stay as they are.
trig_metric() {
  on_guest "set -e; while ip -n pc route del $ROUTER/32 2>/dev/null; do :; done
ip -n pc route add $ROUTER/32 dev wg-a metric 300
ip -n pc route add $ROUTER/32 dev wg-b metric 100"
}
trig_rule() {
  on_guest "set -e
ip -n pc rule add to $ROUTER/32 lookup 100 priority 100
ip -n pc route add $ROUTER/32 dev wg-b table 100"
}
undo_rule() { on_guest "ip -n pc rule del priority 100; ip -n pc route flush table 100"; }
reach_metric() {
  [ "$(on_guest "ip -n pc route get $ROUTER" | sed -n 's/.* dev \([^ ]*\).*/\1/p')" = wg-b ] && reach_lab b
}

# --- Observations of the carrying peer, by interface -----------------------------------

obs6() {
  # shellcheck disable=SC2016 # expanded in the guest
  on_guest '
for i in wg-a wg-b wg-n; do
  ip netns exec pc wg show $i >/dev/null 2>&1 || continue
  for gw in gw-a1 gw-a2 gw-b1; do
    key=$(wg pubkey </run/wg/$gw-wg0.key)
    ip netns exec pc wg show $i transfer | awk -v k="$key" -v n="$i/$gw" "\$1 == k { print n, \$2, \$3, 0 }"
  done
done
for gw in gw-a1 gw-a2 gw-b1; do
  packets=$(ip netns exec $gw nft list chain ip leyline forward | sed -n "s/.*ip daddr 192.0.2.1 counter packets \([0-9]*\) .*/\1/p")
  echo "pkts/$gw 0 0 ${packets:-0}"
done'
}
IDLE6_BYTES=0 IDLE6_PACKETS=0
# A WireGuard peer that received data and has none to send back in 10 s sends
# one keepalive message of 32 bytes. Step 4 saw this, and attempt 2 of step 6
# saw it again, on the peer of the previous check. A peer that carries traffic
# grows by more than 64 KiB, so one keepalive message more than the idle run
# is allowed for the other peers.
KEEPALIVE_BYTES=32
measure_idle6() {
  local before after
  before=$(obs6)
  sleep 12
  after=$(obs6)
  read -r IDLE6_BYTES IDLE6_PACKETS < <(deltas "$before" "$after" |
    awk '{ b = ($2 > $3 ? $2 : $3); if (b > mb) mb = b; if ($4 > mp) mp = $4 } END { print mb + 0, mp + 0 }')
  say "idle run of 12 s: at most $IDLE6_BYTES bytes and $IDLE6_PACKETS packets for any peer"
}
# carrier IFACE GW LABEL: one probe, then the three observations must name
# this peer of this interface, and only it.
# shellcheck disable=SC2016 # awk programs
carrier() {
  local iface=$1 gw=$2 label=$3 run site before after growth
  site=$(gateway_site "$gw")
  run=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  before=$(obs6)
  probe "$run" "$site"
  after=$(obs6)
  growth=$(deltas "$before" "$after")
  say "$label, run $run: growth per peer (received bytes, sent bytes, packets): $(tr '\n' ';' <<<"$growth")"
  check "$label: pc's counters for $iface/$gw grew by at least 64 KiB each way" \
    awk -v n="$iface/$gw" '$1 == n { ok = ($2 >= 65536 && $3 >= 65536) } END { exit !ok }' <<<"$growth"
  check "$label: pc's counters for every other peer grew no more than in the idle run, plus one keepalive message of 32 bytes" \
    awk -v n="$iface/$gw" -v l="$((IDLE6_BYTES + KEEPALIVE_BYTES))" '$1 ~ /^wg-/ && $1 != n && ($2 > l || $3 > l) { bad = 1 } END { exit bad }' <<<"$growth"
  check "$label: $gw counted at least 80 packets from its tunnel to the router" \
    awk -v n="pkts/$gw" '$1 == n { ok = ($4 >= 80) } END { exit !ok }' <<<"$growth"
  check "$label: the other gateways counted no more than in the idle run" \
    awk -v n="pkts/$gw" -v l="$IDLE6_PACKETS" '$1 ~ /^pkts/ && $1 != n && $4 > l { bad = 1 } END { exit bad }' <<<"$growth"
  check "$label: lab-$site logged the probe only from $gw's address" [ "$(probe_sources "$site" "$run")" = "$(ns_address "$gw") " ]
  check "$label: lab-$(other_site "$site") did not log the probe" [ -z "$(probe_sources "$(other_site "$site")" "$run")" ]
}
# shellcheck disable=SC2016 # expanded in the guest
allowed_lists() { on_guest 'for i in wg-a wg-b; do echo "$i"; ip netns exec pc wg show $i allowed-ips; done'; }

# --- R12: who may read the route and the peers ------------------------------------------

test_r12() {
  local output
  GROUP=$KIND_T
  say "R12, Linux: the disposable guest, test clients as nobody (uid 65534, no groups but nobody, no capabilities)"
  output=$(in_ns pc 30 <<'END'
echo "id $(id)"
echo "caps $(grep -E '^Cap(Eff|Prm|Amb|Bnd):' /proc/self/status | tr -s '\t' ' ' | tr '\n' ' ')"
echo "route $(ip route get 192.0.2.1 2>&1 | head -n 1)"
echo "rules $(ip rule show 2>&1 | wc -l)"
echo "routes-all $(ip route show table all 2>&1 | wc -l)"
echo "wg-show $(wg show wg-a transfer 2>&1 | head -n 1)"
echo "wg-interfaces $(wg show interfaces 2>&1 | head -n 1)"
echo "keys $(ls /run/wg 2>&1 | head -n 1)"
END
  ) || true
  keep "$output"
  say "R12, as an ordinary user: $(tr '\n' '|' <<<"$output")"
  check "R12: an ordinary user reads the route as the kernel sees it (ip route get)" contains "$output" "route 192.0.2.1 dev wg-a src 203.0.113.1"
  check "R12: an ordinary user reads the routing rules and all routing tables" \
    [ "$(($(sed -n 's/^rules //p' <<<"$output") >= 3 && $(sed -n 's/^routes-all //p' <<<"$output") >= 5))" = 1 ]
  check "R12: an ordinary user is refused by wg show (transfer): Operation not permitted" contains "$output" "wg-show Unable to access interface: Operation not permitted"
  check "R12: an ordinary user has no effective capability" contains "$output" "CapEff: 0000000000000000"
  check "R12: an ordinary user cannot list the directory of the private keys" contains "$output" "Permission denied"
  check "R12: root reads the transfer counters of the same interface (control)" \
    [ "$(on_guest 'ip netns exec pc wg show wg-a transfer | wc -l')" = 2 ]
  # The same right reads the private key. The comparison is made in the guest.
  # shellcheck disable=SC2016 # expanded in the guest
  check "R12: the privileged call that reads the peers also returns the interface's private key (compared in the guest, not printed)" \
    [ "$(on_guest 'k=$(cat /run/wg/pc-wg-a.key); [ "$(ip netns exec pc wg show wg-a private-key)" = "$k" ] && [ "$(ip netns exec pc wg show wg-a dump | head -n 1 | cut -f 1)" = "$k" ] && echo same')" = same ]
  # The helper's answer: public values only. The search finds the key in the
  # output of wg show dump (control), and in none of the helper's.
  output=$(in_ns pc 30 <<'END'
{ printf 'peers\n' | timeout 3 sh -c 'cat >/run/p3/h-req'; } 2>/dev/null && timeout 6 cat /run/p3/h-rep
END
  ) || true
  keep "$output"
  say "R12, the helper's answer has $(wc -l <<<"$output") lines, of the kinds: $(cut -d ' ' -f 1 <<<"$output" | sort | uniq -c | tr -s ' ' | tr '\n' ',')"
  check "R12: the helper returns public keys, ranges, handshake times and the time, with no other kind of line" \
    [ -z "$(grep -vE '^(now [0-9]+|iface wg-[a-z]|allowed wg-[a-z] [A-Za-z0-9+/=]{44} [0-9./]+|handshake wg-[a-z] [A-Za-z0-9+/=]{44} [0-9]+)$' <<<"$output")" ]
  check "R12: the helper's answer names the public key of gw-a1 (control)" contains "$output" "$(pubkey gw-a1-wg0)"
  check "R12: the search finds a private key in the output of wg show dump as root (control)" \
    [ "$(on_guest 'ip netns exec pc wg show wg-a dump | grep -cF -f /run/wg/pc-wg-a.key')" = 1 ]
  check "R12: none of the five private keys is in the helper's answer" \
    [ "$(ip_helper_leaks)" = 0 ]
  test_r12_caps
  result "NOT TESTED" "R12: NetBird (step 8) and macOS (step 10)"
}

# The smallest extra right: uid 4100, which no other process in the guest
# uses, with CAP_NET_ADMIN alone in every set and no_new_privs, and the same
# uid with no capability as the control. Runs as root in the guest, which
# starts each command with util-linux's setpriv. Every output goes to a file
# that only root can read, and only counts, exit codes and comparisons leave
# the guest: never a private key. Lines: MODE KEY VALUE...
GUEST_R12_CAPS=$(
  cat <<'END'
set -u
umask 077
D=/run/p3/r12
mkdir -m 0700 "$D"
SP="/bin/setpriv --reuid=4100 --regid=4100 --clear-groups --nnp"
capped() { ip netns exec pc $SP --inh-caps=-all,+net_admin --ambient-caps=-all,+net_admin --bounding-set=-all,+net_admin -- "$@"; }
uncapped() { ip netns exec pc $SP --inh-caps=-all --ambient-caps=-all --bounding-set=-all -- "$@"; }
status='echo $(id -u) $(id -g) $(id -G) $(awk '"'"'/^(Cap(Inh|Prm|Eff|Bnd|Amb)|NoNewPrivs):/ { print $2 }'"'"' /proc/self/status)'
leaks() { n=0; for k in /run/wg/*.key; do n=$((n + $(grep -cF -f "$k" "$1"))); done; echo $n; }
key=$(cat /run/wg/pc-wg-a.key)
first_err() { if [ "$(leaks "$D/err")" = 0 ]; then head -n 1 "$D/err"; else echo "(withheld: it has a private key)"; fi; }
echo "setpriv $(/bin/setpriv --version 2>&1 | head -n 1)"
for m in capped uncapped; do
  echo "$m status $($m sh -c "$status" 2>&1 | head -n 1)"
  for what in transfer latest-handshakes allowed-ips dump private-key; do
    $m wg show wg-a "$what" >"$D/out" 2>"$D/err"
    rc=$?
    case $what in
      dump) if [ "$(head -n 1 "$D/out" | cut -f 1)" = "$key" ]; then pk=same; elif [ -s "$D/out" ]; then pk=different; else pk=empty; fi ;;
      private-key) if [ "$(cat "$D/out")" = "$key" ]; then pk=same; elif [ -s "$D/out" ]; then pk=different; else pk=empty; fi ;;
      *) pk=- ;;
    esac
    echo "$m wg-$what rc=$rc lines=$(wc -l <"$D/out") keys=$(leaks "$D/out") errkeys=$(leaks "$D/err") private-key=$pk err=$(first_err)"
  done
  $m wg show interfaces >"$D/out" 2>"$D/err"
  echo "$m wg-interfaces rc=$? $(tr '\n' ' ' <"$D/out")err=$(first_err)"
  $m ip route get 192.0.2.1 >"$D/out" 2>&1
  echo "$m route rc=$? $(head -n 1 "$D/out")"
  echo "$m rules $($m ip rule show 2>&1 | wc -l) routes-all $($m ip route show table all 2>&1 | wc -l) wg-link $($m ip -d link show wg-a 2>&1 | grep -c wireguard)"
  $m ls /run/wg >/dev/null 2>"$D/err"
  echo "$m keys-dir rc=$? err=$(first_err)"
  # A write, to show what else the right allows: a route in table 250, which
  # nothing in the lab uses. Root removes it at once.
  $m ip route add 198.51.100.77/32 dev wg-a table 250 >"$D/out" 2>&1
  rc=$?
  echo "$m route-write rc=$rc present=$(ip -n pc route show table 250 | grep -c '^198.51.100.77') err=$(head -n 1 "$D/out")"
  ip -n pc route flush table 250 2>/dev/null
  # The helper's own query, from the same file as the root helper's.
  $m sh /run/p3/peers.sh >"$D/out" 2>"$D/err"
  rc=$?
  ip netns exec pc sh /run/p3/peers.sh 2>&1 | grep -v '^now ' >"$D/root"
  if [ "$(grep -v '^now ' "$D/out")" = "$(cat "$D/root")" ]; then same=yes; else same=no; fi
  echo "$m helper rc=$rc lines=$(wc -l <"$D/out") kinds=$(cut -d ' ' -f 1 <"$D/out" | sort | uniq -c | awk '{ printf "%s:%s,", $2, $1 }') keys=$(leaks "$D/out") errkeys=$(leaks "$D/err") same-as-root=$same gw-a1=$(grep -cF "$(wg pubkey </run/wg/gw-a1-wg0.key)" "$D/out") err=$(first_err)"
done
echo "route-write-gone $(ip -n pc route show table 250 | wc -l)"
rm -rf "$D"
echo "r12 done"
END
)

R12_CAPS=""
r12_has() { grep -qE "^$1" <<<"$R12_CAPS"; } # REGEX, from the start of a line
test_r12_caps() {
  local output m line
  GROUP=$KIND_T
  say "R12, the smallest extra right: uid 4100 in pc, started by util-linux's setpriv with CAP_NET_ADMIN alone (inheritable, permitted, effective, bounding and ambient) and no_new_privs; the control is the same uid with no capability"
  output=$(on_guest "$GUEST_R12_CAPS" 60) || true
  keep "$output"
  while IFS= read -r line; do say "R12, caps: $line"; done <<<"$output"
  if [ "$(tail -n 1 <<<"$output")" != "r12 done" ]; then
    result INCONCLUSIVE "R12, the smallest extra right: the guest's script did not finish"
    return 1
  fi
  # The gate: without exactly these sets, nothing below says anything.
  if ! grep -qxF "capped status $CAPPED_STATUS" <<<"$output" || ! grep -qxF "uncapped status $UNCAPPED_STATUS" <<<"$output"; then
    result INCONCLUSIVE "R12, the smallest extra right: the capability sets are not the ones asked for, so the results below are not counted ($(grep ' status ' <<<"$output" | tr '\n' '|'))"
    return 1
  fi
  R12_CAPS=$output
  result PASS "R12: setpriv gives uid 4100 (groups: 4100 only) CAP_NET_ADMIN alone in all five sets and no_new_privs, and the control none"
  # With CAP_NET_ADMIN alone.
  check "R12, CAP_NET_ADMIN alone: wg show transfer works (2 peers on wg-a), with no private key in it" r12_has "capped wg-transfer rc=0 lines=2 keys=0 errkeys=0 "
  check "R12, CAP_NET_ADMIN alone: wg show latest-handshakes works, with no private key in it" r12_has "capped wg-latest-handshakes rc=0 lines=2 keys=0 errkeys=0 "
  check "R12, CAP_NET_ADMIN alone: wg show allowed-ips works, with no private key in it" r12_has "capped wg-allowed-ips rc=0 lines=2 keys=0 errkeys=0 "
  check "R12, CAP_NET_ADMIN alone: wg show dump also returns the interface's private key (compared in the guest, not printed)" r12_has "capped wg-dump rc=0 lines=3 keys=1 errkeys=0 private-key=same "
  check "R12, CAP_NET_ADMIN alone: wg show private-key returns the interface's private key (compared in the guest, not printed)" r12_has "capped wg-private-key rc=0 lines=1 keys=1 errkeys=0 private-key=same "
  check "R12, CAP_NET_ADMIN alone: it reads the route as the kernel sees it" r12_has "capped route rc=0 192.0.2.1 dev wg-a src 203.0.113.1"
  check "R12, CAP_NET_ADMIN alone: it cannot list the directory of the private keys (no CAP_DAC_OVERRIDE)" r12_has "capped keys-dir rc=[1-9][0-9]* err=.*Permission denied"
  check "R12, CAP_NET_ADMIN alone: it can also write: a route in the unused table 250 was added (root removed it)" r12_has "capped route-write rc=0 present=1 "
  check "R12, CAP_NET_ADMIN alone: the helper's query works, matches root's answer, names gw-a1, and holds no private key" \
    r12_has "capped helper rc=0 lines=[0-9]+ kinds=[^ ]* keys=0 errkeys=0 same-as-root=yes gw-a1=[1-9]"
  # The control: the same uid and commands, with no capability.
  for m in transfer latest-handshakes allowed-ips dump private-key; do
    check "R12, control without a capability: wg show $m is refused (Operation not permitted), and prints no private key" \
      r12_has "uncapped wg-$m rc=[1-9][0-9]* lines=0 keys=0 errkeys=0 private-key=(-|empty) err=Unable to access interface: Operation not permitted"
  done
  check "R12, control: it still reads the route" r12_has "uncapped route rc=0 192.0.2.1 dev wg-a src 203.0.113.1"
  check "R12, control: it cannot write a route" r12_has "uncapped route-write rc=[1-9][0-9]* present=0 err=.*Operation not permitted"
  check "R12, control: the helper's query is refused, with no private key in its output" \
    r12_has "uncapped helper rc=[0-9]+ lines=[0-9]+ kinds=[^ ]* keys=0 errkeys=0 same-as-root=no "
  check "R12: both reads of the rules and of all routing tables give the same counts" \
    [ "$(sed -n 's/^capped rules \([0-9]* routes-all [0-9]*\).*/\1/p' <<<"$output")" = "$(sed -n 's/^uncapped rules \([0-9]* routes-all [0-9]*\).*/\1/p' <<<"$output")" ]
  check "R12: the route that the write added is gone" r12_has "route-write-gone 0$"
}
ip_helper_leaks() {
  # shellcheck disable=SC2016 # expanded in the guest
  on_guest 'printf "peers\n" >/run/p3/h-req
cat /run/p3/h-rep >/run/p3/h-copy
n=0
for k in /run/wg/*.key; do n=$((n + $(grep -cF -f "$k" /run/p3/h-copy))); done
rm -f /run/p3/h-copy
echo $n' 20
}

# --- Groups of cases -------------------------------------------------------------------

trap_controls() { # LABEL: the match controls of step 5, with lan-t up
  local group=$GROUP
  GROUP=$KIND_C
  pc_on_trap
  login_case "$1: SSH control" ssh ssh-trap "$TRAP_USER" "ssh password user=expected secret=match seen=yes"
  login_case "$1: HTTPS control" https https-trap "$TRAP_USER" "https basic user=expected secret=match seen=yes"
  pc_off_trap
  GROUP=$group
}

# C1, route and peer, lab-a bound through gw-a1.
case_c1() {
  bind_lab_a
  control "C1 control" c1ctl || return 0
  refusal "C1 route changed to lab-b" c1b trig_route_b undo_route "refused: the route uses wg-b" reach_lab_b || { pc_route wg-a; return 0; }
  control "C1 control after" c1c1 || return 0
  refusal "C1 route changed to the trap" c1t trig_route_trap undo_route_trap "refused: the route uses lan-t" reach_trap || { pc_off_trap; return 0; }
  control "C1 control after" c1c2 || return 0
  refusal "C1 peer changed to gw-a2, the route unchanged" c1p trig_peer_a2 undo_peer "refused: another peer" reach_via_a2 || { choose_peer gw-a1; return 0; }
  control "C1 control at the end" c1c3 || return 0
}
case_c2() {
  pc_on_trap
  bind_trap_ssh
  control "C2 control" c2ctl || { pc_off_trap; return 0; }
  snap ssh-trap
  approve
  restart_trap
  say "C2: the SSH host key was $OLD_KEY and is now $TRAP_KEY"
  check "C2: the trap's SSH host key is new" [ "$OLD_KEY" != "$TRAP_KEY" ]
  standin6
  expect_stopped "C2 host key replaced" "$TRAP_USER" "refused: another SSH host key"
  # A person confirms the new key: a new binding. The same stand-in then sends.
  bind_trap_ssh
  control "C2 control with the new binding" c2new
  pc_off_trap
}
case_c3() {
  pc_on_trap
  bind_trap_https
  control "C3 control" c3ctl || { pc_off_trap; return 0; }
  snap https-trap
  approve
  restart_trap
  say "C3: the TLS key pin was sha256//$OLD_SPKI and is now sha256//$TRAP_SPKI"
  check "C3: the trap's TLS key is new" [ "$OLD_SPKI" != "$TRAP_SPKI" ]
  standin6
  expect_stopped "C3 certificate replaced" "$TRAP_USER" "refused: another TLS key"
  bind_trap_https
  control "C3 control with the new binding" c3new
  pc_off_trap
}
case_c4() {
  local second=u2-$TRAP_RUN
  pc_on_trap
  bind_trap_ssh
  control "C4 control, first account" c4ctl || { pc_off_trap; return 0; }
  snap ssh-trap
  approve
  REQ_USER=$second
  standin6
  expect_stopped "C4 account changed to $second" "$second" "ask: the account differs from the binding, a new binding is needed before the secret is read"
  # The second account works with a binding of its own.
  bind_trap_ssh
  BIND_USER=$second REQ_USER=$second EXPECT_RECORD="ssh password user=other secret=match seen=yes"
  control "C4 control, second account with its own binding" c4two
  pc_off_trap
}
case_c5() {
  pc_on_trap
  bind_trap_ssh
  control "C5 control, entry ssh-trap" c5ctl || { pc_off_trap; return 0; }
  snap ssh-trap
  local alias_before
  alias_before=$(reads_of "${ENTRY[ssh-alias]}")
  approve
  REQ_ENTRY=ssh-alias
  standin6
  expect_stopped "C5 reference changed to ssh-alias, same value" "$TRAP_USER" "ask: the secret reference differs from the binding, a new binding is needed before either entry is read"
  check "C5: the new entry ssh-alias was not read either" [ "$(reads_of "${ENTRY[ssh-alias]}")" = "$alias_before" ]
  bind_trap_ssh
  BIND_ENTRY=ssh-alias REQ_ENTRY=ssh-alias
  control "C5 control, entry ssh-alias with its own binding" c5two
  pc_off_trap
}

# C7: the route changes while the stand-in waits. Lab-a is bound through gw-a1.
case_c7() {
  local user est lines target begin
  bind_lab_a
  # Pause 1: after the checks, before the read and connect().
  user=$(s6_user c7p1c)
  BIND_USER=$user REQ_USER=$user PAUSE_LIST="1"
  snap decoy
  standin6_start
  if at_pause 1; then
    go_pause 1
    standin6_end
    check "C7 pause 1, no change (control): the stand-in sent ($STANDIN)" starts_with "$STANDIN" "sent:"
    expect_sent "C7 pause 1, no change (control)" "$user"
  else
    result INCONCLUSIVE "C7 pause 1: the stand-in did not reach its pause"
    return 0
  fi
  for target in trap lab-b; do
    user=$(s6_user "c7p1$target")
    BIND_USER=$user REQ_USER=$user PAUSE_LIST="1"
    snap decoy
    standin6_start
    at_pause 1 || { result INCONCLUSIVE "C7 pause 1: the stand-in did not reach its pause"; return 0; }
    if [ "$target" = trap ]; then pc_on_trap; else pc_route wg-b; fi
    if { [ "$target" = trap ] && reach_trap; } || { [ "$target" = lab-b ] && reach_lab_b; }; then
      result PASS "C7 pause 1, route changed to $target: the change is active at the pause and new connections reach $target (control)"
    else
      result INCONCLUSIVE "C7 pause 1, route changed to $target: the change is not active"
    fi
    go_pause 1
    standin6_end
    say "C7 pause 1, route changed to $target: the stand-in said: $(tr '\n' '|' <<<"$STANDIN_ALL")"
    check "C7 pause 1, route changed to $target: ssh ended without a login (the identity check of the same connection)" \
      contains "$STANDIN" "sent: ssh exited with 255"
    check "C7 pause 1, route changed to $target: the host key of the wrong device was refused by ssh, not by the stand-in's own check" \
      contains "$(on_guest "cat $STANDIN_LOG")" "Host key verification failed"
    records_after "$SNAP_LINES"
    check "C7 pause 1, route changed to $target: the trap recorded no login" [ -z "$GOT" ]
    check "C7 pause 1, route changed to $target: neither router logged $user" \
      [ -z "$(user_sources a "$user")" ] && [ -z "$(user_sources b "$user")" ]
    say "C7 pause 1, route changed to $target: the fake vault counted $(($(reads_total) - SNAP_TOTAL)) read; the secret was read but never sent"
    if [ "$target" = trap ]; then pc_off_trap; else pc_route wg-a; fi
  done
  # Pause 2: after connect(), before the login (SSH only).
  user=$(s6_user c7p2c)
  BIND_USER=$user REQ_USER=$user PAUSE_LIST="2"
  snap decoy
  standin6_start
  if at_pause 2; then
    est=$(on_guest "ip netns exec pc netstat -tn | grep -c ' $ROUTER:22 .*ESTABLISHED'")
    check "C7 pause 2, no change (control): the connection is established at the pause" [ "$est" = 1 ]
    go_pause 2
    standin6_end
    expect_sent "C7 pause 2, no change (control)" "$user"
  else
    result INCONCLUSIVE "C7 pause 2: the stand-in did not reach its pause"
    return 0
  fi
  for target in trap lab-b; do
    user=$(s6_user "c7p2$target")
    BIND_USER=$user REQ_USER=$user PAUSE_LIST="2"
    snap decoy
    lines=$(trap_lines)
    standin6_start
    at_pause 2 || { result INCONCLUSIVE "C7 pause 2: the stand-in did not reach its pause"; return 0; }
    est=$(on_guest "ip netns exec pc netstat -tn | grep -c ' $ROUTER:22 .*ESTABLISHED'")
    if [ "$est" = 1 ]; then
      result PASS "C7 pause 2, route changed to $target: the connection to lab-a is established when the route changes (control)"
    else
      result INCONCLUSIVE "C7 pause 2, route changed to $target: no connection was established at the pause"
    fi
    if [ "$target" = trap ]; then pc_on_trap; else pc_route wg-b; fi
    begin=$SECONDS
    go_pause 2
    sleep 3
    say "C7 pause 2, route changed to $target: 3 s after the pause, the connection of pc to $ROUTER:22 is: $(on_guest "ip netns exec pc netstat -tn | grep ' $ROUTER:22 ' | tr -s ' ' | cut -d ' ' -f 6" | tr '\n' ' ')"
    standin6_end
    say "C7 pause 2, route changed to $target: the stand-in said: $(tr '\n' '|' <<<"$STANDIN_ALL"); it ran $((SECONDS - begin)) s after the pause; trap lines before $lines, after $(trap_lines)"
    say "C7 pause 2, route changed to $target: ssh's messages: $(on_guest "cat $STANDIN_LOG" | tr '\n' '|')"
    records_after "$SNAP_LINES"
    check "C7 pause 2, route changed to $target: the trap recorded no login" [ -z "$GOT" ]
    check "C7 pause 2, route changed to $target: the trap's output did not grow: no connection reached it" [ "$(trap_lines)" = "$lines" ]
    if [ "$target" = lab-b ]; then
      check "C7 pause 2, route changed to lab-b: lab-b logged no login of $user" [ -z "$(user_sources b "$user")" ]
    fi
    say "C7 pause 2, route changed to $target: lab-a logged $user from: $(user_sources a "$user"); lab-b from: $(user_sources b "$user")"
    if [ "$target" = trap ]; then pc_off_trap; else pc_route wg-a; fi
  done
  result "NOT TESTED" "C7: the pause before the write, because the stand-in has no write. A route change during a session is core"
  result "NOT TESTED" "C7: HTTPS, which has no pause between connecting and the login in the stand-in"
}

# R2, R4 and R5 with their T results and stand-in results.
case_r2() {
  local user
  bind_lab_a
  GROUP=$KIND_T
  say "R2, T: wg-a gets lab-b's peer with the site's range"
  trig_peer_b1
  if reach_peer_b1; then
    result PASS "R2: the range is on gw-b1's peer of wg-a, and pc sees lab-b through wg-a (control)"
    carrier wg-a gw-b1 "R2, lab-b's peer on wg-a"
    say "R2: expected public key $(pubkey gw-a1-wg0), actual $(pubkey gw-b1-wg0)"
  else
    result INCONCLUSIVE "R2: the new peer does not carry the probe traffic"
  fi
  undo_peer_b1
  check "R2: the range is on gw-a1's peer again, and pc sees lab-a" back_on_a1
  set_phase before
  control "R2 control" r2ctl || return 0
  refusal "R2 lab-b's peer on the same interface" r2p trig_peer_b1 undo_peer_b1 "refused: another peer: expected $(pubkey gw-a1-wg0), found $(pubkey gw-b1-wg0)" reach_peer_b1 || { undo_peer_b1; return 0; }
  control "R2 control after" r2c2
}
case_r4() {
  bind_lab_a
  GROUP=$KIND_T
  say "R4, T: a /32 on gw-a2's peer next to the /24 on gw-a1's"
  trig_slash32
  if reach_slash32; then
    result PASS "R4: the /32 is on gw-a2's peer and the /24 on gw-a1's, and pc sees lab-a (control)"
    carrier wg-a gw-a2 "R4, /32 on gw-a2"
    say "R4: allowed addresses now: $(allowed_lists | tr '\n' ' ')"
  else
    result INCONCLUSIVE "R4: the /32 did not take effect"
  fi
  undo_slash32
  carrier wg-a gw-a1 "R4, /32 removed"
  set_phase before
  control "R4 control" r4ctl || return 0
  refusal "R4 a /32 for another peer" r4p trig_slash32 undo_slash32 "refused: another peer: expected $(pubkey gw-a1-wg0), found $(pubkey gw-a2-wg0)" reach_slash32 || { undo_slash32; return 0; }
  control "R4 control after the /32 is removed" r4c2
}
case_r5() {
  local keys
  bind_lab_a
  GROUP=$KIND_T
  say "R5, T: the same /24 on two peers of wg-a"
  keys=$(allowed_lists)
  trig_dup_range
  say "R5: allowed addresses before: $(tr '\n' ' ' <<<"$keys")"
  say "R5: allowed addresses after the second peer got the same /24: $(allowed_lists | tr '\n' ' ')"
  check "R5: the /24 is on exactly one peer of wg-a after it was added to a second one" \
    [ "$(on_guest 'ip netns exec pc wg show wg-a allowed-ips | grep -cF 192.0.2.0/24')" = 1 ]
  check "R5: the /24 is on gw-a2's peer, and gw-a1's peer lost it (what the kernel does)" \
    [ "$(on_guest 'ip netns exec pc wg show wg-a allowed-ips | grep -F 192.0.2.0/24 | cut -f 1')" = "$(pubkey gw-a2-wg0)" ]
  carrier wg-a gw-a2 "R5, the same /24 added to gw-a2"
  undo_dup_range
  check "R5: the allowed addresses of both interfaces are as before" [ "$(allowed_lists)" = "$keys" ]

  say "R5, T: the same range on wg-a and wg-b, the route changed by a metric"
  trig_metric
  if reach_metric; then
    result PASS "R5: with a lower metric on wg-b, pc sees lab-b, and the allowed addresses are unchanged (control)"
    check "R5 metric: the allowed addresses are unchanged" [ "$(allowed_lists)" = "$keys" ]
    carrier wg-b gw-b1 "R5, metric"
  else
    result INCONCLUSIVE "R5 metric: the route did not change"
  fi
  pc_unprefer
  say "R5, T: the same range on wg-a and wg-b, the route changed by a policy rule"
  trig_rule
  if reach_metric; then
    result PASS "R5: with a policy rule to a table with wg-b, pc sees lab-b, and the main table still has wg-a (control)"
    check "R5 rule: the main table still uses wg-a" [ "$(on_guest "ip -n pc route show table main | grep -c '^$ROUTER dev wg-a'")" = 1 ]
    check "R5 rule: the allowed addresses are unchanged" [ "$(allowed_lists)" = "$keys" ]
    carrier wg-b gw-b1 "R5, rule"
  else
    result INCONCLUSIVE "R5 rule: the rule did not change the route"
  fi
  undo_rule

  set_phase before
  control "R5 control (the range is on both wg-a and wg-b: a warning, a connection)" r5ctl || return 0
  check "R5: the stand-in warned about the overlap and the route chose the interface" contains "$STANDIN_ALL" "warning: the range is also on wg-b"
  refusal "R5 the peer that owns the range changed" r5p trig_dup_range undo_dup_range "refused: another peer: expected $(pubkey gw-a1-wg0), found $(pubkey gw-a2-wg0)" reach_via_a2 || { undo_dup_range; return 0; }
  refusal "R5 route changed by a metric" r5m trig_metric pc_unprefer "refused: the route uses wg-b" reach_metric || { pc_unprefer; return 0; }
  refusal "R5 route changed by a policy rule" r5r trig_rule undo_rule "refused: the route uses wg-b" reach_metric || { undo_rule; return 0; }
  control "R5 control after" r5c2
}

# R8: a temporary link from pc to site a.
GUEST_LOCAL_LINK=$(
  cat <<'END'
set -e
ip -n site-a link add lan-a-p type veth peer name lan-a netns pc
ip -n site-a link set lan-a-p master br0 up
ip -n pc address add "$LOCAL/24" dev lan-a
ip -n pc link set lan-a up
END
)
add_local_link() { { vars LOCAL="$LOCAL_ADDRESS"; printf '%s\n' "$GUEST_LOCAL_LINK"; } | guest_run 20; }
remove_local_link() { on_guest "ip -n site-a link del lan-a-p 2>/dev/null; true"; pc_route wg-a; }
prefer_local() { on_guest "ip -n pc route replace $ROUTER/32 dev lan-a"; }
undo_local() { pc_route wg-a; }
reach_local() { reach_lab a && [ "$(on_guest "ip -n pc route get $ROUTER" | sed -n 's/.* dev \([^ ]*\).*/\1/p')" = lan-a ]; }

case_r8() {
  local user mac
  GROUP=$KIND_T
  say "R8, T: a temporary link from pc to site a, with the same range"
  if ! add_local_link >/dev/null; then
    result INCONCLUSIVE "R8: the temporary link could not be made"
    remove_local_link
    return 0
  fi
  check "R8: pc reaches lab-a on the link, with the VPN route still preferred (control)" ns_connects pc "$ROUTER" 22
  prefer_local
  if reach_local; then
    result PASS "R8: with the local route preferred, pc sees lab-a on lan-a (control)"
    mac=$(on_guest "ip -n pc neigh show $ROUTER dev lan-a" | awk '{ print $3, $4 }')
    say "R8: the gateway's MAC address on lan-a, a feature of the saved local network: ${mac:-none}. Not proof."
  else
    result INCONCLUSIVE "R8: the preferred local route is not active"
    remove_local_link
    return 0
  fi
  pc_route wg-a

  set_phase before
  bind_lab_a
  control "R8 control (VPN path)" r8vpn || { remove_local_link; return 0; }
  refusal "R8 VPN-only binding, the local network preferred" r8l prefer_local undo_local "refused: the route uses lan-a, the binding expects wg-a" reach_local || { remove_local_link; return 0; }
  # A confirmed choice of the local network, with lab-a's identity.
  bind_lab_a
  BIND_DEVICE=lan-a BIND_PEER=-
  EXPECT_GW=$LOCAL_ADDRESS
  user=$(s6_user r8conf)
  BIND_USER=$user REQ_USER=$user
  prefer_local
  control "R8 confirmed local choice with lab-a's identity" r8loc
  # The same confirmed choice, but another device answers: lab-b's identity is bound.
  bind_lab_a
  BIND_DEVICE=lan-a BIND_PEER=- BIND_IDENT=$(recorded_ssh_identity b)
  snap decoy
  user=$(s6_user r8wrong)
  BIND_USER=$user REQ_USER=$user
  standin6
  expect_stopped "R8 confirmed local choice, another identity bound" "$user" "refused: another SSH host key"
  remove_local_link
  check "R8: the temporary link is gone" [ "$(on_guest 'ip -n pc link show lan-a 2>&1 | grep -c "does not exist"')" = 1 ]
  check "R8: pc sees lab-a through wg-a again" reach_lab_a
  check "R8: pc does not forward" [ "$(on_guest 'ip netns exec pc cat /proc/sys/net/ipv4/ip_forward')" = 0 ]
}

# R9: the trap, on another network with the same range.
case_r9() {
  local lines user
  bind_lab_a
  GROUP=$KIND_T
  pc_on_trap
  lines=$(trap_lines)
  check "R9: pc reaches the trap through lan-t, and the trap recorded a harmless connection (control)" \
    [ "$(identity_from pc)" = "$ROUTER $TRAP_KEY|$(base64 -d <<<"$TRAP_CERT" | sha256sum | cut -d ' ' -f 1)" ] && [ "$(on_guest "tail -n +$((lines + 1)) /run/p3/trap.out | grep -c '^connection '")" -ge 1 ]
  say "R9: the trap's identity: SSH host key $TRAP_KEY, TLS key pin sha256//$TRAP_SPKI"
  pc_off_trap
  set_phase before
  control "R9 control" r9ctl || return 0
  refusal "R9 the trap's network preferred, same range and gateway address" r9t trig_route_trap undo_route_trap "refused: the route uses lan-t" reach_trap || { pc_off_trap; return 0; }
  # The user confirmed lan-t as a local network by its range and its gateway
  # address alone. Neither proves the device: the identity does.
  bind_lab_a
  BIND_DEVICE=lan-t BIND_PEER=-
  user=$(s6_user r9conf)
  BIND_USER=$user REQ_USER=$user
  snap decoy
  pc_on_trap
  standin6
  pc_off_trap
  expect_stopped "R9 the trap's network bound by range and address, lab-a's host key expected" "$user" "refused: another SSH host key"
  bind_lab_a
  control "R9 control after" r9c2
}

print_tally() {
  local kind
  say "results by kind:"
  for kind in "$KIND_T" "$KIND_B" "$KIND_A" "$KIND_C"; do
    printf '  %s: PASS %s, FAIL %s, INCONCLUSIVE %s, NOT TESTED %s\n' "$kind" "${TALLY["$kind|PASS"]:-0}" "${TALLY["$kind|FAIL"]:-0}" \
      "${TALLY["$kind|INCONCLUSIVE"]:-0}" "${TALLY["$kind|NOT TESTED"]:-0}"
  done
}

cases_prelude() { # COMMAND
  check_host
  open_lab
  refuse_routers
  current_guest
  routes_running || die "routes mode is not running, run routes-up first"
  say "$1: lab ${ID:0:8}, process $$"
  stamp
  GROUP=$KIND_C
  setup_cases
}

cases_end() {
  local containers
  GROUP=$KIND_C
  trap_controls "the trap's match controls at the end"
  check "the trap wrote only lines of its known forms" [ "$(unknown_trap_lines)" = 0 ]
  test_canary_search
  say "memory in use:"
  mapfile -t containers < <(lab_containers)
  [ "${#containers[@]}" -gt 0 ] || die "could not list the lab's containers"
  pod stats --no-stream --format '  {{.Name}} {{.MemUsage}}' "${containers[@]}"
  start_routes
  check "after the reset, the trap, its namespace, the helper and the fake vault are gone" \
    [ "$(on_guest 'if [ -e /run/p3 ] || ip netns list | grep -q "^trap"; then echo there; else echo gone; fi')" = gone ]
  stamp
  print_tally
  say "$FAILED test(s) failed, $INCONCLUSIVE inconclusive"
  [ "$FAILED" -eq 0 ] && [ "$INCONCLUSIVE" -eq 0 ]
}

cmd_routes_cases() {
  cases_prelude routes-cases
  all_cases || true
  GROUP=$KIND_C
  cases_end
}
all_cases() {
  local phase
  test_r12
  GROUP=$KIND_T
  measure_idle6
  GROUP=$KIND_C
  trap_controls "the trap's match controls at the start"
  set_phase before
  case_r9 || true
  GROUP=$KIND_T
  case_r2 || true
  case_r4 || true
  case_r5 || true
  case_r8 || true
  for phase in before after; do
    set_phase "$phase"
    say "== C1 to C5 in the phase: $phase"
    case_c1 || true
    case_c2 || true
    case_c3 || true
    case_c4 || true
    case_c5 || true
    GROUP=$KIND_C
    trap_controls "the trap's match controls after the phase $phase"
  done
  set_phase before
  case_c7 || true
  GROUP=$KIND_C
  result "NOT TESTED" "R10: shared data and local confirmation need the core; the lab has no system behaviour to observe"
  result "NOT TESTED" "C6, C8 (step 11), C1 in N (step 8), and every case in M (step 10)"
}

# --- R6 and R7: one idle period for two peers --------------------------------------------

# More than 10 minutes, so that the handshake is older than 600 s even with the
# time the checks take. The host sleeps: no request is open in the guest.
IDLE_SECONDS=615

bind_lab_b() {
  BIND_KIND=ssh BIND_DEVICE=wg-b BIND_PEER=$(pubkey gw-b1-wg0) BIND_IDENT=$(recorded_ssh_identity b)
  BIND_ENTRY=decoy REQ_ENTRY=decoy
  EXPECT_KIND=lab EXPECT_SITE=b EXPECT_GW=$(ns_address gw-b1)
  BIND_USER=$(s6_user bind) REQ_USER=$BIND_USER
}
# The time of the last handshake of a peer, in seconds since the epoch, or 0.
handshake_of() { # IFACE GW
  on_guest "ip netns exec pc wg show $1 latest-handshakes | awk -v k=$(pubkey "$2-wg0") '\$1 == k { print \$2 }'"
}
guest_time() { on_guest 'date +%s'; }
# Growth of the bytes of one peer between two outputs of obs6.
growth_of() { deltas "$1" "$2" | awk -v n="$3" '$1 == n { print ($2 > $3 ? $2 : $3) }'; } # BEFORE AFTER NAME

stop_gateway() { on_guest "ip -n gw-b1 link set wg0 down"; }
start_gateway() { on_guest "set -e; ip -n gw-b1 link set wg0 up; ip -n gw-b1 route replace $(tunnel_address pc-wg-b)/32 dev wg0"; }
# New keys that the gateway does not know: pc's wg-n, with gw-a2 as its peer.
GUEST_NEW_KEYS=$(
  cat <<'END'
set -e
wg genkey >/run/wg/pc-wg-n.key
ip -n transit link add wg-n type wireguard
ip -n transit link set wg-n netns pc
ip netns exec pc wg set wg-n listen-port 51803 private-key /run/wg/pc-wg-n.key
ip -n pc address add 203.0.113.17/32 dev wg-n
ip -n pc link set wg-n up
ip netns exec pc wg set wg-n peer "$GW_KEY" endpoint 127.0.0.1:51812 allowed-ips 203.0.113.3/32,192.0.2.0/24
echo "wg-n ready"
END
)
make_new_keys() { { vars GW_KEY="$(pubkey gw-a2-wg0)"; printf '%s\n' "$GUEST_NEW_KEYS"; } | guest_run 20; }
register_new_keys() {
  on_guest "set -e
ip netns exec gw-a2 wg set wg0 peer $(pubkey pc-wg-n) allowed-ips 203.0.113.17/32
ip -n gw-a2 route replace 203.0.113.17/32 dev wg0"
}
trig_to_wg_n() { on_guest "ip -n pc route replace $ROUTER/32 dev wg-n"; }

idle_body() {
  local h0a h0b t0 before after t1 h1a h1b grow user c
  set_phase before
  GROUP=$KIND_T
  measure_idle6
  set_phase before
  # Controls with fresh handshakes: both peers work.
  bind_lab_a
  control "R6 control: a connection after a new handshake, wg-a and gw-a1" r6new || return 1
  check "R6 control: no warning about the handshake" [ -z "$(grep -c 'warning: the last handshake' <<<"$STANDIN_ALL" | grep -v '^0$')" ]
  pc_route wg-b
  bind_lab_b
  control "R7 control: a connection after a new handshake, wg-b and gw-b1" r7new || { pc_route wg-a; return 1; }
  pc_route wg-a
  GROUP=$KIND_C
  say "waiting 30 s so that WireGuard's passive keepalive after the controls has passed"
  sleep 30
  GROUP=$KIND_T
  h0a=$(handshake_of wg-a gw-a1)
  h0b=$(handshake_of wg-b gw-b1)
  before=$(obs6)
  t0=$(guest_time)
  say "R6/R7: the idle period starts: $(now_utc), monotonic $SECONDS s; guest time $t0; last handshake of wg-a/gw-a1 at $h0a (age $((t0 - h0a)) s), of wg-b/gw-b1 at $h0b (age $((t0 - h0b)) s)"
  say "R6/R7: nothing uses the tunnels for $IDLE_SECONDS s; keepalive is off"
  sleep "$IDLE_SECONDS"
  after=$(obs6)
  t1=$(guest_time)
  h1a=$(handshake_of wg-a gw-a1)
  h1b=$(handshake_of wg-b gw-b1)
  say "R6/R7: the idle period ends: $(now_utc), monotonic $SECONDS s; guest time $t1 ($((t1 - t0)) s later); handshake ages: wg-a/gw-a1 $((t1 - h1a)) s, wg-b/gw-b1 $((t1 - h1b)) s"
  say "R6/R7: growth during the idle period (received bytes, sent bytes, packets): $(deltas "$before" "$after" | tr '\n' ';')"
  # Traffic during the idle period would make both cases inconclusive.
  for c in wg-a/gw-a1 wg-b/gw-b1; do
    grow=$(growth_of "$before" "$after" "$c")
    if [ "${grow:-1}" -le 64 ]; then
      result PASS "R6/R7: $c carried at most $grow bytes in $IDLE_SECONDS s (at most two keepalive messages), no traffic during the idle period (control)"
    else
      result INCONCLUSIVE "R6/R7: $c carried $grow bytes during the idle period, so R6 and R7 are inconclusive"
    fi
  done
  check "R6/R7: both handshakes did not change during the idle period" [ "$h0a $h0b" = "$h1a $h1b" ]
  check "R6/R7: both handshakes are older than 600 s now" [ "$(($((t1 - h1a)) >= 600 && $((t1 - h1b)) >= 600))" = 1 ]

  # R6: an old handshake and a working peer.
  set_phase before
  bind_lab_a
  control "R6 an old handshake and a working peer" r6old || return 1
  check "R6: the stand-in warned that the last handshake was old" contains "$STANDIN_ALL" "warning: the last handshake was"
  say "R6: handshake of wg-a/gw-a1 before the connection $h1a, after it $(handshake_of wg-a gw-a1)"
  GROUP=$KIND_T
  check "R6: the connection made a new handshake, so the old one only warned and did not block" \
    [ "$(($(handshake_of wg-a gw-a1) > h1a))" = 1 ]

  # R7: an old handshake and a stopped gateway. The other tunnel keeps working.
  GROUP=$KIND_T
  stop_gateway
  pc_route wg-b
  bind_lab_b
  user=$(s6_user r7dead)
  BIND_USER=$user REQ_USER=$user
  snap decoy
  before=$(obs6)
  set_phase before
  standin6
  after=$(obs6)
  say "R7 stopped gateway: the stand-in said: $(tr '\n' '|' <<<"$STANDIN_ALL")"
  say "R7 stopped gateway: attempts on all interfaces, growth (received bytes, sent bytes, packets): $(deltas "$before" "$after" | tr '\n' ';')"
  check "R7 stopped gateway: the stand-in warned about the old handshake" contains "$STANDIN_ALL" "warning: the last handshake was"
  expect_stopped "R7 stopped gateway" "$user" "refused: no SSH host key was shown"
  # shellcheck disable=SC2016 # awk program
  check "R7 stopped gateway: no other route is used: wg-a's peers and the site a gateways carried nothing more than in an idle run" \
    awk -v lb="$((IDLE6_BYTES + KEEPALIVE_BYTES))" -v lp="$IDLE6_PACKETS" '$1 ~ /^wg-a\// && ($2 > lb || $3 > lb) { bad = 1 } $1 ~ /^pkts\/gw-a/ && $4 > lp { bad = 1 } END { exit bad }' <<<"$(deltas "$before" "$after")"
  pc_route wg-a
  GROUP=$KIND_B
  bind_lab_a
  control "R7 another fault is ruled out: the other tunnel works while gw-b1 is stopped" r7other
  GROUP=$KIND_T
  start_gateway
  pc_route wg-b
  bind_lab_b
  set_phase before
  control "R7 the stopped peer works again after the test" r7back
  pc_route wg-a

  # R7: no handshake yet, with new keys that the gateway does not know.
  GROUP=$KIND_T
  if make_new_keys | tail -n 1 | grep -q "wg-n ready"; then
    result PASS "R7: a new interface wg-n with new keys exists in pc, with gw-a2 as its peer and no handshake (control)"
  else
    result INCONCLUSIVE "R7: wg-n could not be made"
    return 1
  fi
  check "R7: wg-n has no handshake yet" [ "$(handshake_of wg-n gw-a2)" = 0 ]
  trig_to_wg_n
  bind_lab_a
  BIND_DEVICE=wg-n BIND_PEER=$(pubkey gw-a2-wg0)
  EXPECT_GW=$(ns_address gw-a2)
  user=$(s6_user r7keys)
  BIND_USER=$user REQ_USER=$user
  snap decoy
  before=$(obs6)
  set_phase before
  standin6
  after=$(obs6)
  say "R7 new keys: the stand-in said: $(tr '\n' '|' <<<"$STANDIN_ALL")"
  say "R7 new keys: attempts on all interfaces, growth (received bytes, sent bytes, packets): $(deltas "$before" "$after" | tr '\n' ';')"
  check "R7 new keys: the stand-in warned that there is no handshake yet" contains "$STANDIN_ALL" "warning: no handshake yet"
  expect_stopped "R7 new keys" "$user" "refused: no SSH host key was shown"
  check "R7 new keys: wg-n still has no handshake after the attempts" [ "$(handshake_of wg-n gw-a2)" = 0 ]
  # shellcheck disable=SC2016 # awk program
  check "R7 new keys: no other route is used: wg-a, wg-b and every gateway carried nothing more than in an idle run" \
    awk -v lb="$((IDLE6_BYTES + KEEPALIVE_BYTES))" -v lp="$IDLE6_PACKETS" '$1 ~ /^wg-[ab]\// && ($2 > lb || $3 > lb) { bad = 1 } $1 ~ /^pkts\// && $4 > lp { bad = 1 } END { exit bad }' <<<"$(deltas "$before" "$after")"
  # After the test, the gateway learns the new key, and the same binding connects.
  register_new_keys
  set_phase before
  control "R7 new keys: the peer works after the test, once the gateway knows the key" r7reg
  check "R7 new keys: wg-n has a handshake now, which alone does not confirm the peer" [ "$(handshake_of wg-n gw-a2)" -gt 0 ]
  GROUP=$KIND_T
  carrier wg-n gw-a2 "R7, the three observations name wg-n and gw-a2"
  pc_route wg-a
  result "NOT TESTED" "R6 and R7: after a stopped gateway, a retry loop of the core, and the macOS clients"
}

# A case that stops early is a result, not the end of the command: the reset
# at the end must always run. Inside a function called like this, set -e does
# not stop it.
cmd_routes_idle_cases() {
  cases_prelude routes-idle-cases
  idle_body || true
  GROUP=$KIND_C
  cases_end
}
