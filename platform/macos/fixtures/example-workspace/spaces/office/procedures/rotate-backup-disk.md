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

Swaps the backup disk on web01 for the other one.

## When to use it

Every Friday.

## Steps

1. Unmount the disk on web01.
2. Take it away, and plug in the other one.

## Expected result

The new disk is mounted, and the next backup runs.

## Verification

Read the mount points on web01.

## Rollback

Plug the first disk in again, mount it on web01, and let the next backup run on it.
