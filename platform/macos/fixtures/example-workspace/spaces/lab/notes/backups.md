# Backups

nas01 keeps 14 daily and 8 weekly copies of server01. vm01 is not backed
up: it can be built again from its configuration.

| What | Where | How often |
|---|---|---|
| server01 | nas01 | daily |
| router01 | nas01 | weekly |

> Old copies are removed by the NAS. If its disk fills up, check that task
> first.
