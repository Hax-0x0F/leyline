#!/bin/sh
# Create and install the RD Gateway lab VM under qemu:///system.
# Needs: the privileged steps in README.md, fetch.sh and prepare.sh done.
#
# Usage: create-vm.sh   (LAB_DIR defaults to ~/leyline-lab; BRIDGE to br0)
set -eu
LAB_DIR=${LAB_DIR:-$HOME/leyline-lab}
NAME=${NAME:-leyline-rdgw}
BRIDGE=${BRIDGE:-br0}
VM=$LAB_DIR/rdgw/vm
export LIBVIRT_DEFAULT_URI=qemu:///system

virsh list >/dev/null
[ -s "$VM/unattend.iso" ] || { echo "run prepare.sh first" >&2; exit 1; }

# The ISOs stay in iso/; hard links put them in the directory qemu may read.
ln -f "$LAB_DIR/iso/ws2025-eval-en-us.iso" "$VM/ws2025-eval-en-us.iso"
ln -f "$LAB_DIR/iso/virtio-win-0.1.302.iso" "$VM/virtio-win.iso"

# UEFI without Secure Boot; libvirt picks Fedora's 4M qcow2 firmware, whose
# qcow2 NVRAM lets internal snapshots work.
if [ -e "$VM/$NAME.qcow2" ] || virsh dominfo "$NAME" >/dev/null 2>&1; then
  echo "$NAME already exists; revert to a snapshot instead (README)" >&2; exit 1
fi
qemu-img create -q -f qcow2 "$VM/$NAME.qcow2" 40G
virt-install --print-xml \
  --name "$NAME" --osinfo win2k25 \
  --memory 4096 --vcpus 4 --cpu host-passthrough --machine q35 \
  --boot firmware=efi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=no \
  --disk "path=$VM/$NAME.qcow2,format=qcow2,bus=virtio,boot.order=1" \
  --disk "path=$VM/ws2025-eval-en-us.iso,device=cdrom,bus=sata,readonly=on,boot.order=2" \
  --disk "path=$VM/virtio-win.iso,device=cdrom,bus=sata,readonly=on" \
  --disk "path=$VM/unattend.iso,device=cdrom,bus=sata,readonly=on" \
  --network "bridge=$BRIDGE,model=virtio" \
  --channel unix,target.type=virtio,name=org.qemu.guest_agent.0 \
  --graphics vnc,listen=127.0.0.1 \
  > "$VM/$NAME.xml"
virsh define "$VM/$NAME.xml"
virsh dumpxml "$NAME" | grep -E '<loader|<nvram'

# Prove a snapshot works before the long install, then remove it.
virsh snapshot-create-as "$NAME" probe
virsh snapshot-delete "$NAME" probe

# The Windows boot loader waits for a key before it boots from the CD.
virsh start "$NAME"
i=0
while [ $i -lt 20 ]; do virsh send-key "$NAME" KEY_ENTER >/dev/null 2>&1 || true; sleep 1; i=$((i + 1)); done
echo "installing; watch with: virsh screenshot $NAME $VM/screen.ppm"
