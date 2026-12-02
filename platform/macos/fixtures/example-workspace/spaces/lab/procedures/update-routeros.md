---
schema: leyline/v0
kind: procedure
id: eeeeeeee-0000-4000-8000-000000000030
title: Update RouterOS on router01
effect: change
owner: Lab
applies_to:
  resources: [eeeeeeee-0000-4000-8000-000000000020]
---

# Update RouterOS on router01

## When to use it

A new long-term release is out, and the lab has no open problems.

## Steps

1. Export the configuration and copy it to nas01:

   ```text
   /export file=before-update
   ```

2. Check for the update in the long-term channel:

   ```text
   /system/package/update/set channel=long-term
   /system/package/update/check-for-updates
   ```

3. Install it and let the router restart:

   ```text
   /system/package/update/install
   ```

## Expected result

router01 runs the new version, and every interface is up.

## Verification

Read the version and the interfaces, and open a session to server01
through the router.

## Rollback

Downgrade to the previous version with the saved package, then import the
exported configuration if anything differs.
