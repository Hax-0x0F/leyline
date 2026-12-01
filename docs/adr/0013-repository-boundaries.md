# 0013: Application, data and connectors are separate

- Status: proposed
- Date: 2026-12-01

## Context

Leyline opens workspaces, but is not one. If application code, real data,
connectors and local state are mixed, private data can leak and each part
becomes hard to change.

## Decision

| Place | Holds |
|---|---|
| Application repository (this one) | code, schema, documentation, synthetic examples |
| Workspace repositories or folders | resources, networks, notes, procedures, expected fingerprints and peers |
| Connector repositories | code of MCP servers, without workspace data |
| Local state on each computer | approvals, trusted identities, secret bindings, connector settings, local reads, audit log |
| Vaults | secrets |

- Users choose which workspaces to open. The application repository never contains a real one, and **has no submodules**. Several workspaces can be open at once, and each is separate ([ADR 0003](0003-workspace-data.md)).
- The only contract between the application and a workspace is the versioned schema. Importers for existing inventories live in their own repositories.
- The application and connectors communicate only through MCP and the connector tests. Connectors never read a workspace directly.
- Tests use synthetic data from `schema/*/examples/`, from a directory named `fixtures`, or created when the test runs.
- `scripts/check.sh` fails if a Leyline object or a workspace file is anywhere else, or if the repository has submodules. Review still has to catch real data in other formats.

## Consequences

A change can need coordinated updates in several repositories. Schema versions
and connector versions make that visible.
