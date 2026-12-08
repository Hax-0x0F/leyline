# RD Gateway lab

A Windows Server 2025 evaluation VM with the RD Gateway role, under libvirt
on a Linux KVM host. Slice 6d of prototype 6 uses it to test RD Gateway over
HTTP, WebSocket and RPC. The kit was written for an atomic Fedora host
(Bazzite).

Everything here is synthetic. The gateway name is `rdgw.lab.example.com`,
and the addresses in the scripts come from 192.0.2.0/24. Give your own on
the command line.

## Files

| File | Runs on | What it does |
|---|---|---|
| `fetch.sh` | KVM host | downloads the evaluation ISO and the virtio-win ISO; resumable |
| `autounattend.xml` | | the answer file template, with `@…@` placeholders |
| `firstlogon.ps1` | VM | guest tools, OpenSSH Server with the lab key, removes Setup's passwords |
| `prepare.sh` | KVM host | passwords, the VM's SSH key, the unattend CD |
| `create-vm.sh` | KVM host | defines the VM, checks that a snapshot works, starts the install |
| `rdgw-setup.ps1` | VM | RD Gateway role, certificate, CAP, RAP, transports, firewall scope |
| `check-from-client.sh` | client | TCP 443 and the served certificate's SHA-256, read-only |

`prepare.sh` writes the passwords to `~/leyline-lab/secrets/rdgw-admin` and
`rdgw-user` with mode 0600 and never prints them. The rendered answer file
exists only on the unattend CD. `firstlogon.ps1` deletes Setup's copies and
the automatic logon password inside the VM.

## Privileged steps

Run these once on the host, at its console, before anything else. They are
the only steps that need `sudo`.

Bazzite's `ujust setup-virtualization` installs the virt-manager flatpak,
adds kernel arguments for Windows guests and puts the user in the `libvirt`
group. It does not install libvirt itself on images that lack it, so layer
libvirt first:

```sh
sudo rpm-ostree install libvirt-daemon-kvm libvirt-client virt-install xorriso
ujust setup-virtualization virt-on
systemctl reboot
```

After the reboot, let the system QEMU reach the VM directory. The ACLs on
the parents allow search only. The SELinux label covers only `rdgw/vm`:

```sh
mkdir -p ~/leyline-lab/rdgw/vm
setfacl -m u:qemu:x ~ ~/leyline-lab ~/leyline-lab/rdgw
setfacl -m u:qemu:rwx ~/leyline-lab/rdgw/vm
# semanage wants the canonical path: /var/home on atomic Fedora, not /home
sudo semanage fcontext -a -t virt_image_t "$(realpath ~)/leyline-lab/rdgw/vm(/.*)?"
sudo restorecon -Rv ~/leyline-lab/rdgw/vm
```

Then the network. A bridge puts the VM on the LAN as its own host. The
client reaches it directly, and the VM sees the client's real address, which
the firewall scope needs. `netem` can then run on the VM's tap or on the
bridge. The link drops for a few seconds, so do it at the console. Use your
NIC's name and its NetworkManager profile in place of `enp8s0` and
`Wired connection 1`:

```sh
MAC=$(cat /sys/class/net/enp8s0/address)
sudo nmcli con add type bridge ifname br0 con-name br0 bridge.stp no \
     bridge.mac-address "$MAC" ipv4.method auto ipv6.method auto \
     connection.autoconnect-ports yes
sudo nmcli con add type bridge-slave ifname enp8s0 master br0 con-name br0-port-enp8s0
sudo nmcli con modify "Wired connection 1" connection.autoconnect no
sudo nmcli con up br0-port-enp8s0   # takes enp8s0 from the old profile
sudo nmcli con up br0
```

Keeping the NIC's MAC keeps the host's DHCP lease. The other option is NAT:
libvirt's default network with firewalld port forwards for 443 and 3389. It
takes the host's own ports and needs rules kept in step with the VM's
address. The kit assumes the bridge.

`virsh -c qemu:///system list` must work for your user before the next step.

## Order

1. `fetch.sh` (can run before the privileged steps).
2. The privileged steps.
3. `prepare.sh`, then `create-vm.sh`. The VM reports its address through the guest agent:
   `virsh domifaddr leyline-rdgw --source agent`.
4. `virsh snapshot-create-as leyline-rdgw clean-install`, with the VM shut
   down and the unattend CD ejected.
5. Copy `rdgw-setup.ps1` to the VM and run it over SSH with the lab key
   (usage in the script's header). Then snapshot `rdgw-ready`.
6. `check-from-client.sh <vm address>` on the client.

## Reset

```sh
virsh shutdown leyline-rdgw
virsh snapshot-revert leyline-rdgw rdgw-ready   # or clean-install
virsh start leyline-rdgw
```

To remove the lab: `virsh undefine leyline-rdgw --nvram --snapshots-metadata`,
then delete `~/leyline-lab/rdgw`.

## Limits

- The evaluation runs for 180 days and must be activated online within the
  first 10, or it shuts down on its own. `slmgr /xpr` shows the date.
- RD Gateway's UDP transport listens on UDP 3391, not 443.
- The certificate is self-signed and names the VM's DHCP address. Reserve
  that address on the router, or rerun `rdgw-setup.ps1` after it changes.
- Microsoft publishes no hash for the evaluation ISO. The virtio-win ISO's
  hash is checked against the copy inside the project's RPM, whose MD5 is
  published.
- The firewall allows 443, 3391 and 3389 from one client address only, and
  SSH from that client and the KVM host.
