---
schema: leyline/v0
kind: procedure
id: 11111111-1111-4111-8111-11111111110a
title: Check a failed VPN tunnel
effect: read
owner: Network team
applies_to:
  platforms: [routeros]
  versions: 7.x
checked:
  date: "2026-12-01"
  environment: Not run; format example only
---

# Check a failed VPN tunnel

## When to use it

The tunnel is down and the router is reachable.

## Steps

1. Read the state of the tunnel and the time of its last handshake.
2. Check that the route to the remote network uses the tunnel.

## Expected result

The cause is known. Nothing has changed on the router.

## Verification

Not needed, because nothing changes.

## Rollback

Not needed. A fix is a separate procedure and needs an approved plan.
