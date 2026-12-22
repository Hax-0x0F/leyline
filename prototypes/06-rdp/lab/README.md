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
| `netem.sh` | KVM host, root | the link profiles on the lower device of the VM's macvtap ([fourth-slice.md](../fourth-slice.md#link-profiles)) |

`prepare.sh` writes the passwords to `~/leyline-lab/secrets/rdgw-admin` and
`rdgw-user` with mode 0600 and never prints them. The rendered answer file
exists only on the unattend CD. `firstlogon.ps1` deletes Setup's copies and
the automatic logon password inside the VM.

## Privileged steps

Run these once on the host before anything else. They are the only steps
that need `sudo`.

Bazzite's `ujust setup-virtualization` installs the virt-manager flatpak,
adds kernel arguments for Windows guests and puts the user in the `libvirt`
group. It does not install libvirt itself on images that lack it, so layer
libvirt first:

```sh
sudo rpm-ostree install libvirt-daemon-kvm libvirt-client virt-install xorriso
ujust setup-virtualization virt-on
systemctl reboot
```

`virsh -c qemu:///system list` must then work for your user. Everything
after this runs without `sudo`:

- Storage: libvirt's `default` pool at `/var/lib/libvirt/images`, which
  already carries the `virt_image_t` label. `create-vm.sh` uploads the ISOs
  and the answer CD into it with `virsh vol-upload`, so the home directory
  needs no ACL or SELinux change. Define the pool once if it is missing:
  `virsh pool-define-as default dir --target /var/lib/libvirt/images`, then
  `pool-start` and `pool-autostart`.
- Network: macvtap (`type=direct`, mode `bridge`) on the host's LAN
  interface, `enp8s0` here. The VM gets its own LAN address by DHCP and sees
  the client's real address, which the firewall scope needs. The rest of the
  LAN reaches the VM, but the KVM host does not: macvtap carries no traffic
  between the host and its own guests. Run every VM check and SSH session
  from the client. The guest agent still reports the VM's address to the
  host.
- `netem` on the macvtap's lower device (`enp8s0` here), for TCP between
  the client and the VM's port 443 only, needs `sudo`: `netem.sh`, run by
  the person, never in herdr. The macvtap device's own qdiscs see none of
  the guest's traffic ([fourth-slice.md](../fourth-slice.md#shaping-on-the-kvm-host)).

## Order

1. `fetch.sh` (can run before the privileged steps).
2. The privileged steps.
3. `prepare.sh`, then `create-vm.sh`. The VM reports its address through
   the guest agent: `virsh domifaddr leyline-rdgw --source agent`.
4. Shut the VM down, then remove the answer CD from the VM and the pool,
   because it holds the passwords:
   `virsh change-media leyline-rdgw sdc --eject --config` and
   `virsh vol-delete leyline-rdgw-unattend.iso --pool default`. Then
   `virsh snapshot-create-as leyline-rdgw clean-install`.
5. Copy the lab key (`~/leyline-lab/rdgw/ssh/id_ed25519`) to the client.
   From there, copy `rdgw-setup.ps1` to the VM and run it over SSH (usage in
   the script's header). Then snapshot `rdgw-ready`.
6. `check-from-client.sh <vm address>` on the client.

## Reset

```sh
virsh shutdown leyline-rdgw
virsh snapshot-revert leyline-rdgw rdgw-ready   # or clean-install
virsh start leyline-rdgw
```

To remove the lab: `virsh undefine leyline-rdgw --nvram --snapshots-metadata`,
delete its volumes from the `default` pool with `virsh vol-delete`, then
delete `~/leyline-lab/rdgw`. The two ISO volumes are copies of the files in
`~/leyline-lab/iso` (about 9 GB). Once no VM uses them, delete either copy.

## Limits

- The evaluation runs for 180 days and must be activated online within the
  first 10, or it shuts down on its own. `slmgr /xpr` shows the date.
- RD Gateway's UDP transport listens on UDP 3391, not 443. On 26100 the
  `RDS:` drive has no transport settings, and `rdgw-setup.ps1` uses the WMI
  class `Win32_TSGatewayServerSettings`. It does not name its transport
  types. Types 0 and 1 both listen on TCP 443 and type 2 on UDP 3391.
- Without credentials, `/remoteDesktopGateway/` (HTTP transport, with an
  `RDG-Connection-Id` header) and `/rpc/rpcproxy.dll` (RPC over HTTP) both
  answer 401 with Negotiate and NTLM. The HTTP transport also offers Basic
  and Digest.
- The scoped rules allow 443 (TCP, and UDP for IIS QUIC), 3391, 3389 and
  SSH from one client address. The scope was checked from that client only. No second
  machine tested that other addresses are refused. Inbound rules that allow
  any port from any address remain for Windows app packages and Remote
  Desktop shadowing. `rdgw-setup.ps1` turns off Wi-Fi Direct's rules, which
  allowed the System process, and with it HTTP.sys on 443.
- The certificate is self-signed and names the VM's DHCP address. Reserve
  that address on the router, or rerun `rdgw-setup.ps1` after it changes.
- Microsoft publishes no hash for the evaluation ISO. The virtio-win ISO's
  hash is checked against the copy inside the project's RPM, whose MD5 is
  published.
