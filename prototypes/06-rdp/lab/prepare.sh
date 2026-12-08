#!/bin/sh
# Prepare the RD Gateway lab on the KVM host, without privileges:
# passwords, the SSH key for the VM, and the unattend CD.
# Prints no secret. Re-running keeps existing passwords and keys.
#
# Usage: prepare.sh   (LAB_DIR defaults to ~/leyline-lab; KIT_DIR to this script's directory)
set -eu
LAB_DIR=${LAB_DIR:-$HOME/leyline-lab}
KIT_DIR=${KIT_DIR:-$(cd "$(dirname "$0")" && pwd)}
COMPUTER_NAME=${COMPUTER_NAME:-RDGW}
USER_NAME=${USER_NAME:-rdgwtest}
SECRETS=$LAB_DIR/secrets
BUILD=$LAB_DIR/rdgw/build
umask 077
mkdir -p "$SECRETS" "$BUILD/cd" "$LAB_DIR/rdgw/ssh" "$LAB_DIR/rdgw/vm"

# A password Windows accepts: 20 characters, all four classes, no XML specials.
newpass() {
  [ -s "$1" ] && return 0
  python3 -I -c '
import secrets, string, sys
sym = "-_.#!"
alpha = string.ascii_letters + string.digits + sym
while True:
    p = "".join(secrets.choice(alpha) for _ in range(20))
    if (any(c.islower() for c in p) and any(c.isupper() for c in p)
            and any(c.isdigit() for c in p) and any(c in sym for c in p)):
        break
open(sys.argv[1], "w").write(p)
' "$1"
}
newpass "$SECRETS/rdgw-admin"
newpass "$SECRETS/rdgw-user"
chmod 600 "$SECRETS/rdgw-admin" "$SECRETS/rdgw-user"

KEY=$LAB_DIR/rdgw/ssh/id_ed25519
[ -s "$KEY" ] || ssh-keygen -q -t ed25519 -N '' -C leyline-rdgw-lab -f "$KEY"

# Render the answer file; the passwords go from file to file only.
python3 -I - "$KIT_DIR/autounattend.xml" "$BUILD/cd/autounattend.xml" \
  "$SECRETS/rdgw-admin" "$SECRETS/rdgw-user" "$COMPUTER_NAME" "$USER_NAME" <<'EOF'
import re, sys
src, dst, admin, user, name, uname = sys.argv[1:]
t = open(src, encoding="utf-8").read()
for k, v in (("@ADMIN_PASSWORD@", open(admin).read().strip()),
             ("@USER_PASSWORD@", open(user).read().strip()),
             ("@COMPUTER_NAME@", name), ("@USER_NAME@", uname)):
    t = t.replace(k, v)
assert not re.search(r"@[A-Z_]+@", t.split("-->", 1)[1]), "unreplaced placeholder"
open(dst, "w", encoding="utf-8").write(t)
EOF
cp "$KIT_DIR/firstlogon.ps1" "$BUILD/cd/"
cp "$KEY.pub" "$BUILD/cd/admin_key.pub"

if ! command -v xorriso >/dev/null; then
  rm -f "$BUILD/cd/autounattend.xml"
  echo "xorriso is missing: layer it (README, privileged steps), then run this again" >&2
  exit 3
fi
xorriso -as mkisofs -quiet -J -r -V UNATTEND -o "$LAB_DIR/rdgw/vm/unattend.iso" "$BUILD/cd"
chmod 600 "$LAB_DIR/rdgw/vm/unattend.iso"
rm -f "$BUILD/cd/autounattend.xml"
echo "unattend CD: $LAB_DIR/rdgw/vm/unattend.iso"
echo "passwords: $SECRETS/rdgw-admin, $SECRETS/rdgw-user (not shown)"
echo "VM key: $KEY"
