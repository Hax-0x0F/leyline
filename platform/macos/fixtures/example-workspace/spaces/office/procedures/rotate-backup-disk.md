---
schema: leyline/v0
kind: procedure
id: eeeeeeee-0000-4000-8000-00000000004c
title: Rotate the backup disk
effect: change
owner: Office
applies_to:
  platforms: [linux]
---

# Rotate the backup disk

This draft has no rollback section yet, so the check shows a warning.

## When to use it

Every Friday.

## Steps

1. Unmount the disk on web01.
2. Take it away, and plug in the other one.

## Expected result

The new disk is mounted, and the next backup runs.

## Verification

Read the mount points on web01.
