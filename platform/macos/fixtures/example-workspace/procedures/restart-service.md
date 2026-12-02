---
schema: leyline/v0
kind: procedure
id: eeeeeeee-0000-4000-8000-000000000003
title: Restart a Linux service
effect: change
owner: Operations
applies_to:
  platforms: [linux]
---

# Restart a Linux service

## When to use it

A service has stopped answering, and its logs show no other cause.

## Steps

1. Read the service's state and its last log lines:

   ```text
   systemctl status example.service
   journalctl -u example.service -n 50
   ```

2. Restart it:

   ```text
   sudo systemctl restart example.service
   ```

## Expected result

The service is `active (running)` and answers again.

## Verification

Read the state again, and check the service from a client.

## Rollback

A restart cannot be undone. If the service does not start, read its logs and stop.
