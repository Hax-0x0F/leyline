#!/bin/sh
# Create and install the RD Gateway lab VM under qemu:///system.
# Needs: libvirt (README), fetch.sh and prepare.sh done. No sudo.
#
# The disk and the media live in libvirt's `default` pool
# (/var/lib/libvirt/images, already labelled for QEMU), so nothing in the
# home directory needs an ACL or an SELinux label. The NIC is macvtap on the
# host's LAN interface: the VM gets its own LAN address by DHCP, which the
# rest of the LAN reaches and the KVM host itself does not.
#
# Usage: create-vm.sh   (LAB_DIR defaults to ~/leyline-lab; NIC to enp8s0)
set -eu
LAB_DIR=${LAB_DIR:-$HOME/leyline-lab}
NAME=${NAME:-leyline-rdgw}
NIC=${NIC:-enp8s0}
POOL=${POOL:-default}
export LIBVIRT_DEFAULT_URI=qemu:///system

virsh pool-info "$POOL" >/dev/null || {
  echo "no pool $POOL; define it: virsh pool-define-as $POOL dir --target /var/lib/libvirt/images" >&2
  exit 1
}
[ -s "$LAB_DIR/rdgw/vm/unattend.iso" ] || { echo "run prepare.sh first" >&2; exit 1; }
if virsh dominfo "$NAME" >/dev/null 2>&1 || virsh vol-info "$NAME.qcow2" --pool "$POOL" >/dev/null 2>&1; then
  echo "$NAME already exists; revert to a snapshot instead (README)" >&2; exit 1
fi

# Copy a file into the pool as a volume, unless a volume of that size is there.
upload() { # file volume
  size=$(stat -c %s "$1")
  have=$(virsh vol-info "$2" --pool "$POOL" --bytes 2>/dev/null | awk '/^Capacity/{print $2}')
  [ "$have" = "$size" ] && return 0
  virsh vol-delete "$2" --pool "$POOL" >/dev/null 2>&1 || true
  virsh vol-create-as "$POOL" "$2" "$size" --format raw >/dev/null
  virsh vol-upload "$2" "$1" --pool "$POOL"
}
upload "$LAB_DIR/iso/ws2025-eval-en-us.iso" ws2025-eval-en-us.iso
upload "$LAB_DIR/iso/virtio-win-0.1.302.iso" virtio-win-0.1.302.iso
# The answer CD holds the passwords: it stays in the pool only until the install ends.
upload "$LAB_DIR/rdgw/vm/unattend.iso" "$NAME-unattend.iso"

virsh vol-create-as "$POOL" "$NAME.qcow2" 40G --format qcow2 >/dev/null

# UEFI without Secure Boot; libvirt picks Fedora's 4M qcow2 firmware, whose
# qcow2 NVRAM lets internal snapshots work.
virt-install --print-xml \
  --name "$NAME" --osinfo win2k25 \
  --memory 4096 --vcpus 4 --cpu host-passthrough --machine q35 \
  --boot firmware=efi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=no \
  --disk "vol=$POOL/$NAME.qcow2,bus=virtio,boot.order=1" \
  --disk "vol=$POOL/ws2025-eval-en-us.iso,device=cdrom,bus=sata,readonly=on,boot.order=2" \
  --disk "vol=$POOL/virtio-win-0.1.302.iso,device=cdrom,bus=sata,readonly=on" \
  --disk "vol=$POOL/$NAME-unattend.iso,device=cdrom,bus=sata,readonly=on" \
  --network "type=direct,source=$NIC,source.mode=bridge,model=virtio" \
  --channel unix,target.type=virtio,name=org.qemu.guest_agent.0 \
  --graphics vnc,listen=127.0.0.1 \
  > "$LAB_DIR/rdgw/$NAME.xml"
virsh define "$LAB_DIR/rdgw/$NAME.xml"
virsh dumpxml "$NAME" | grep -E '<loader|<nvram'

# Prove a snapshot works before the long install, then remove it.
virsh snapshot-create-as "$NAME" probe
virsh snapshot-delete "$NAME" probe

# The Windows boot loader waits a few seconds for a key before it boots from
# the CD. Keys sent later reach Setup's window and press its Cancel button,
# so send them only during the first 8 seconds.
virsh start "$NAME"
i=0
while [ $i -lt 8 ]; do virsh send-key "$NAME" KEY_ENTER >/dev/null 2>&1 || true; sleep 1; i=$((i + 1)); done
echo "installing; watch with: virsh screenshot $NAME $LAB_DIR/rdgw/screen.png"
