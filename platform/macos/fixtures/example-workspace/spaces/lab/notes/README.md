# Home lab

The lab is for trying things before they reach the office. Nothing here is
in production, but the NAS keeps the only copy of some backups.

- The router and the switch are in the rack, with the server.
- The NAS is under the desk.
- Remote access is through WireGuard. Check the tunnel first when nothing
  answers: see the shared procedure **Check a failed VPN tunnel**.

## Where to look

- The [NAS](../resources/nas01.yml#id=eeeeeeee-0000-4000-8000-000000000024) and its
  [web panel](../resources/nas01.yml#id=eeeeeeee-0000-4000-8000-000000000024&access=panel).
  What it backs up is in [Backups](backups.md).
- The [server](../resources/server01.yml#id=eeeeeeee-0000-4000-8000-000000000022) and its
  [SSH entry](../resources/server01.yml#id=eeeeeeee-0000-4000-8000-000000000022&access=ssh), and the notes on
  the [router](router01.md) and the [guest network](wifi/guest-network.md).
- The procedure [Update RouterOS](../procedures/update-routeros.md).

## Before you change something

- [ ] Read the notes of the resource.
- [ ] Check that the latest backup on nas01 finished.
- [ ] Write down what you changed.

Vendor documentation: <https://docs.example.com/routeros/>
