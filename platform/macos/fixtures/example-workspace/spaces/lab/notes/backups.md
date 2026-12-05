# Backups

[nas01](../resources/nas01.yml#id=eeeeeeee-0000-4000-8000-000000000024) keeps 14 daily and 8 weekly copies of
[server01](../resources/server01.yml#id=eeeeeeee-0000-4000-8000-000000000022). vm01 is not backed
up: it can be built again from its configuration.

| What | Where | How often |
|---|---|---|
| server01 | nas01 | daily |
| router01 | nas01 | weekly |

> Old copies are removed by the NAS. If its disk fills up, check that task
> first.
