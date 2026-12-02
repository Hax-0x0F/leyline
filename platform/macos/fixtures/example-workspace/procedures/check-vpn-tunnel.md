---
schema: leyline/v0
kind: procedure
id: eeeeeeee-0000-4000-8000-000000000002
title: Check a failed VPN tunnel
effect: read
owner: Network team
applies_to:
  platforms: [routeros]
  versions: 7.x
checked:
  date: "2026-11-15"
  environment: Example lab
tags: [vpn]
---

# Check a failed VPN tunnel

## When to use it

A WireGuard tunnel is down, and the router at either end is reachable.

## Steps

1. Read the state of the interface and the time of its last handshake:

   ```text
   /interface/wireguard/peers/print detail
   ```

2. Check that the route to the remote network uses the tunnel:

   ```text
   /ip/route/print where dst-address=198.51.100.0/24
   ```

3. Compare the peer's public key with the one in the route's expected peers.

## Expected result

The cause is known. Nothing has changed on the router.

## Verification

Not needed, because nothing changes.

## Rollback

Not needed. A fix is a separate procedure.
