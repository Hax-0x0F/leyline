# shellcheck shell=bash
# Step 1 of prototype 3: builds the Linux guest and checks it alone, without a
# network card. Uses the functions in host.sh and tests.sh. lab.sh adds
# guest.sh as GUEST_INIT.

# Alpine's linux-virt is the long-term kernel 6.18, built for virtual machines.
KERNEL_PACKAGE=linux-virt=6.18.66-r0
# From step 3, the guest also has the client tools of the lab's client image,
# with the same pins, to check the routers' identities from inside. From R12,
# util-linux's setpriv (it brings libcap-ng), to run a command as an ordinary
# user with CAP_NET_ADMIN alone, which BusyBox's setpriv cannot do.
GUEST_PACKAGES=("$KERNEL_PACKAGE" wireguard-tools-wg=1.0.20260223-r0 iproute2-minimal=7.0.0-r0 nftables=1.1.6-r1
  "${CLIENT_PACKAGES[@]}" setpriv=2.42.3-r1)
# Only in the image, not in the guest: QEMU, and socat for the control channel.
IMAGE_PACKAGES=("$QEMU_PACKAGE" socat=1.8.1.3-r0)
# The guest image's label with its build id.
BUILD_LABEL=leyline.lab.guest-build
# From step 5: the trap and the fake vault, two static programs from
# p3-tools/. p3-tools/build.sh makes them on the computer that runs lab.sh,
# which sends them only with routes-build, as TOOL_DATA: one line per program,
# its name and its bytes in base64. Each is pinned by SHA-256.
GUEST_TOOLS=(leyline-trap=f3461d35ca94ceed61f1a0389a9676298436395dedb5ae3ef72716c4918707c5
  leyline-fake-vault=dc9278ed9f4265b39194e407f88ee0e5ffa6d086962e26d1715b2254fa668d1c)
TOOL_DATA=""

# Runs in the build container, with the build id, guest.sh, the image's own
# packages as one word list, and the guest's packages. The guest is the container's own Alpine system as
# one initramfs, so it needs no disk and all of its files are in RAM. QEMU is
# installed afterwards, so it is only in the image, like socat. apk checks the signatures
# of its indexes with the keys in the base image. The guest tools come on
# stdin, and their pins in TOOLS.
GUEST_BUILD=$(
  cat <<'END'
set -o pipefail
build=$1 init=$2 image=$3
shift 3
installed() { apk list --installed --repositories-file /dev/null | sort; }

apk add --no-cache -q "$@"
installed >/tmp/guest-packages
mkdir -p /usr/local/bin
cat >/tmp/tools
for pin in $TOOLS; do
  name=${pin%%=*}
  grep "^$name " /tmp/tools | cut -d ' ' -f 2 | base64 -d >"/usr/local/bin/$name"
  chmod 755 "/usr/local/bin/$name"
  [ "$(sha256sum <"/usr/local/bin/$name" | cut -d ' ' -f 1)" = "${pin#*=}" ]
done
rm /tmp/tools
mkdir /guest /tmp/root
cd /
cp -a bin etc lib root sbin usr var /tmp/root
cp boot/vmlinuz-virt /guest/vmlinuz
cd /tmp/root
mkdir dev proc run sys tmp
# Podman makes these three, and they can describe the host.
rm -f etc/hosts etc/hostname etc/resolv.conf
printf '%s\n' "$build" >build-id
printf '%s\n' "$init" >init
chmod 755 init
find . | cpio -o -H newc | gzip >/guest/initramfs
gzip -dc </guest/initramfs | cpio -t | grep -Ex '(\./)?init' >/dev/null
cd /guest
rm -r /tmp/root

# shellcheck disable=SC2086 # a list of pins, split on purpose
apk add --no-cache -q $image
installed >/tmp/image-packages
{
  echo "build $build"
  for file in vmlinuz initramfs; do
    [ -s "$file" ]
    echo "file $file: $(($(wc -c <"$file"))) bytes, SHA-256 $(sha256sum <"$file" | cut -d ' ' -f 1)"
  done
  for pin in $TOOLS; do
    file=/usr/local/bin/${pin%%=*}
    echo "tool ${pin%%=*}: $(($(wc -c <"$file"))) bytes, SHA-256 $(sha256sum <"$file" | cut -d ' ' -f 1)"
  done
  sed 's/^/guest package: /' /tmp/guest-packages
  grep -vxFf /tmp/guest-packages /tmp/image-packages | sed 's/^/image only: /'
} >record
for pin in "$@"; do
  grep -F "guest package: ${pin%%=*}-${pin#*=} " record >/dev/null
done
for pin in $image; do
  grep -F "image only: ${pin%%=*}-${pin#*=} " record >/dev/null
done
rm /tmp/guest-packages /tmp/image-packages
echo "guest build complete"
END
)

# Changes with the pins, the build script and guest.sh.
guest_build_id() {
  printf '%s\n' "$BASE_IMAGE" "${IMAGE_PACKAGES[@]}" "${GUEST_PACKAGES[@]}" "${GUEST_TOOLS[@]}" "$GUEST_BUILD" "$GUEST_INIT" |
    sha256sum | cut -d ' ' -f 1
}

# TOOL_DATA holds exactly the pinned guest tools.
tools_match() {
  local pin line
  [ -n "$TOOL_DATA" ] && [ "$(wc -l <<<"$TOOL_DATA")" -eq "${#GUEST_TOOLS[@]}" ] || return 1
  for pin in "${GUEST_TOOLS[@]}"; do
    line=$(grep "^${pin%%=*} " <<<"$TOOL_DATA") || return 1
    [ "$(cut -d ' ' -f 2 <<<"$line" | base64 -d | sha256sum | cut -d ' ' -f 1)" = "${pin#*=}" ] || return 1
  done
}

# Like build_image. The image gets its name only in the commit, after the whole
# build has passed. Podman enforces the time limit, even if this script dies.
build_guest() {
  local last
  if pod image exists "$ROUTES_IMAGE"; then
    say "the guest image already exists and is kept"
    return 0
  fi
  tools_match || die "the guest tools are missing or differ from GUEST_TOOLS in routes.sh: run labs/chr/p3-tools/build.sh where lab.sh runs, and compare the SHA-256 it prints"
  guard $((2 * GB))
  pull_base
  say "building $ROUTES_IMAGE"
  # The tools go to the build on stdin, never through the lab's own stdin.
  last=$(printf '%s\n' "$TOOL_DATA" | pod_in run -i --name "$ROUTES_BUILD" --label "$LABEL=$ID" --pull=never --restart no --timeout 900 \
    --security-opt no-new-privileges --log-driver none --env "TOOLS=${GUEST_TOOLS[*]}" \
    --cpus 1 --memory 1g --memory-swap 1g --pids-limit 128 "$BASE_IMAGE" \
    sh -euc "$GUEST_BUILD" sh "$(guest_build_id)" "$GUEST_INIT" "${IMAGE_PACKAGES[*]}" "${GUEST_PACKAGES[@]}" |
    tail -n 1) || die "the guest build failed, so there is no guest image"
  [ "$last" = "guest build complete" ] || die "the guest build did not finish, so there is no guest image"
  pod commit -q --change "LABEL $LABEL=$ID" --change "LABEL $BUILD_LABEL=$(guest_build_id)" \
    "$ROUTES_BUILD" "$ROUTES_IMAGE" >/dev/null
  pod rm "$ROUTES_BUILD" >/dev/null
}

# Prints what the build recorded, from a short container without a network.
show_guest() {
  local record
  record=$(pod run --rm --name "$ROUTES_GUEST" --label "$LABEL=$ID" --pull=never --timeout 30 \
    --network none --cap-drop all --security-opt no-new-privileges --read-only \
    --log-driver none --memory 64m --memory-swap 64m --pids-limit 16 \
    "$ROUTES_IMAGE" cat /guest/record) || die "could not read the record in the guest image"
  say "$record"
  say "image: $(pod image inspect -f '{{.Id}}, {{.Size}} bytes' "$ROUTES_IMAGE")"
  [[ $record == "build $(guest_build_id)"$'\n'* ]] ||
    die "the guest image has other pins or scripts, run routes-remove and then routes-build"
}

# The image must exist and have the current pins and scripts. The build id is
# also a label of the image, so this needs no container.
current_guest() {
  pod image exists "$ROUTES_IMAGE" || die "there is no guest image, run routes-build first"
  [ "$(pod image inspect -f "{{index .Labels \"$BUILD_LABEL\"}}" "$ROUTES_IMAGE")" = "$(guest_build_id)" ] ||
    die "the guest image has other pins or scripts, run routes-remove and then routes-build"
}

# --- The guest's answer --------------------------------------------------------

# From a log on stdin, prints the lines between the markers. It fails unless
# each marker is there exactly once, in the right order.
guest_answer() {
  awk '
    $0 == "leyline-guest begin" { begins++; inside = 1; next }
    $0 == "leyline-guest end" { ends++; inside = 0; next }
    inside { print }
    END { exit !(begins == 1 && ends == 1 && !inside) }'
}
only_known_lines() { # ANSWER
  awk '
    /^package [^ ]+ [^ ]+$/ { next }
    /^(build|kernel|memory-kb|disk-mounts|links-before|wireguard|tun|netns|nftables|links-after|setpriv|capped|uncapped) [^ ]/ { next }
    /^tool [^ ]+ [0-9a-f]+ [0-9]+$/ { next }
    { unknown = 1 }
    END { exit unknown }' <<<"$1"
}
value() { # ANSWER KEY: fails unless there is exactly one line with this key
  awk -v key="$2" '
    $1 == key { count++; found = substr($0, length(key) + 2) }
    END { if (count != 1) exit 1; print found }' <<<"$1"
}
has_value() { # ANSWER KEY VALUE
  local found
  found=$(value "$1" "$2") && [ "$found" = "$3" ]
}
starts_with_value() { # ANSWER KEY PREFIX
  local found
  found=$(value "$1" "$2") && [[ $found == "$3"* ]]
}
# What a command sees when setpriv runs it as in guest.sh and cases.sh: uid,
# gid, groups, then CapInh, CapPrm, CapEff, CapBnd and CapAmb (CAP_NET_ADMIN
# is bit 12), and NoNewPrivs.
CAPPED_STATUS="4100 4100 4100 0000000000001000 0000000000001000 0000000000001000 0000000000001000 0000000000001000 1"
UNCAPPED_STATUS="4100 4100 4100 0000000000000000 0000000000000000 0000000000000000 0000000000000000 0000000000000000 1"
has_package() { # ANSWER NAME=VERSION
  awk -v name="${2%%=*}" -v version="${2#*=}" '
    $1 == "package" && $2 == name { count++; same = ($3 "" == version "") }
    END { exit !(count == 1 && same) }' <<<"$1"
}
# has_tool ANSWER NAME SHA-256: one line for it, with the pinned hash, and the
# program ran and ended with its usage error (2).
has_tool() {
  awk -v name="$2" -v hash="$3" '
    $1 == "tool" && $2 == name { count++; same = ($3 == hash && $4 == "2") }
    END { exit !(count == 1 && same) }' <<<"$1"
}
memory_fits() { # ANSWER: total and available memory, and at most 768 MiB
  local memory
  memory=$(value "$1" memory-kb) || return 1
  [[ $memory =~ ^([1-9][0-9]{0,8})\ ([1-9][0-9]{0,8})$ ]] || return 1
  [ "${BASH_REMATCH[1]}" -le $((768 * 1024)) ] && [ "${BASH_REMATCH[2]}" -le "${BASH_REMATCH[1]}" ]
}

# check_guest STATE LOG: every check must get one clear answer to pass.
check_guest() {
  local answer pin key version=${KERNEL_PACKAGE#*=}
  check "the guest turns itself off in time, and QEMU reports no error" [ "$1" = "exited 0" ]
  if answer=$(guest_answer <<<"$2"); then
    result PASS "the guest's answer is complete"
  else
    result FAIL "the guest's answer is complete"
    answer=""
  fi
  check "the answer has only expected lines" only_known_lines "$answer"
  check "the image has the current pins and scripts" has_value "$answer" build "$(guest_build_id)"
  # Alpine's release name for 1.2.3-r4 is 1.2.3-4-virt.
  version=${version%-r*}-${version##*-r}-virt
  check "the running kernel is $version" has_value "$answer" kernel "$version"
  for pin in "${GUEST_PACKAGES[@]}"; do
    check "the guest has $pin" has_package "$answer" "$pin"
  done
  for pin in "${GUEST_TOOLS[@]}"; do
    check "the guest has ${pin%%=*} with its pinned SHA-256, and it runs" has_tool "$answer" "${pin%%=*}" "${pin#*=}"
  done
  check "util-linux's setpriv runs (R12): $(value "$answer" setpriv || echo "no clear answer")" \
    starts_with_value "$answer" setpriv "setpriv from util-linux 2.42.3"
  check "setpriv leaves uid 4100 with CAP_NET_ADMIN alone in every set, and no_new_privs (R12)" \
    has_value "$answer" capped "$CAPPED_STATUS"
  check "setpriv leaves uid 4100 with no capability, and no_new_privs (R12)" \
    has_value "$answer" uncapped "$UNCAPPED_STATUS"
  check "the guest has at most 768 MiB of memory" memory_fits "$answer"
  check "the guest has no file system on a disk" has_value "$answer" disk-mounts 0
  check "the guest has only lo before the checks, so no network card" has_value "$answer" links-before lo
  for key in wireguard tun netns nftables; do
    check "$key: created, seen, removed and gone" has_value "$answer" "$key" ok
  done
  check "the guest has only lo after the checks" has_value "$answer" links-after lo
  say "guest memory in KiB, total and available: $(value "$answer" memory-kb || echo "no clear answer")"
}

# --- Commands ------------------------------------------------------------------

cmd_routes_build() {
  check_host
  init_lab
  refuse_routers
  refuse_routes_mode
  remove_helpers
  build_guest
  show_guest
}

cmd_routes_check() {
  local state log errors end
  check_host
  open_lab
  refuse_routers
  refuse_routes_mode
  remove_helpers
  pod image exists "$ROUTES_IMAGE" || die "there is no guest image, run routes-build first"
  guard $((GB / 10))
  say "starting the guest without a network card, for at most 60 s"
  # The console shows only the most serious kernel messages. After a panic,
  # the kernel restarts at once, and -no-reboot makes QEMU end instead.
  # Podman stops the guest after 90 s, even if this script dies.
  pod run -d --name "$ROUTES_GUEST" --label "$LABEL=$ID" --pull=never --restart no --timeout 90 \
    --network none --device /dev/kvm \
    --cap-drop all --security-opt no-new-privileges --read-only \
    --cpus 1 --memory 960m --memory-swap 960m --pids-limit 64 \
    --log-driver k8s-file --log-opt max-size=1mb "$ROUTES_IMAGE" \
    qemu-system-x86_64 -nodefaults -no-user-config -display none -nic none -no-reboot \
    -machine q35,accel=kvm -cpu host -smp 1 -m 768 \
    -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
    -kernel /guest/vmlinuz -initrd /guest/initramfs \
    -append "console=ttyS0 loglevel=1 panic=-1" -serial stdio >/dev/null
  end=$((SECONDS + 60))
  while running "$ROUTES_GUEST" && [ "$SECONDS" -lt "$end" ]; do sleep 1; done
  state=$(pod container inspect -f '{{.State.Status}} {{.State.ExitCode}}' "$ROUTES_GUEST") || state=unknown
  # Only stdout is the guest's console. QEMU's own messages are on stderr.
  log=$(pod logs "$ROUTES_GUEST" 2>/dev/null | LC_ALL=C tr -cd '[:print:]\n') || log=""
  errors=$(pod logs "$ROUTES_GUEST" 2>&1 >/dev/null | LC_ALL=C tr -cd '[:print:]\n') || errors="could not read them"
  remove "$ROUTES_GUEST"
  check_guest "$state" "$log"
  check "the guest's container is removed" gone "$ROUTES_GUEST"
  say "$FAILED check(s) failed"
  if [ "$FAILED" -gt 0 ]; then
    say "container state: $state"
    say "end of QEMU's messages:"
    tail -n 5 <<<"$errors"
    say "end of the guest's console:"
    tail -n 40 <<<"$log"
    return 1
  fi
}

# Removes only what routes-build and routes-check create.
cmd_routes_remove() {
  open_lab
  refuse_routes_mode
  remove "$ROUTES_BUILD"
  remove "$ROUTES_GUEST"
  remove_image "$ROUTES_IMAGE"
  if pod image exists "$ROUTES_IMAGE"; then die "the guest image is still there"; fi
  say "the guest image is removed; the routers and the other images are kept"
}
