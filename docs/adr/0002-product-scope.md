# 0002: Product scope

- Status: accepted
- Date: 2026-12-01
- Note: proposed ADRs extend this scope: [connectors, including task services](0011-connector-hub.md), and [views that Claude can see and use](0012-shared-views.md).

## Decision

Leyline holds **connections and the knowledge of how to do things**.

- **Manual MVP:** resources, web, SSH, RDP, WinBox, notes, procedures, search, secrets, routes, and shared workspaces.
- **Claude MVP:** scoped Claude Code sessions, device reads, reviewed new and updated entries (including vault items), and approved device changes.
- **General purpose, for single users and teams.** The top-level unit is a *space*, such as a lab, a site or an organisation. The model assumes no business structure.
- **Existing automation stays.** Ansible, OpenTofu and similar tools remain the source of truth for configuration. Procedures link to them.

### Non-goals

A server of our own, distribution through app stores, Windows, mobile apps, monitoring,
configuration management, our own LLM chat or agent loop in the MVP, and
providers other than Anthropic in the MVP. The gateway speaks standard MCP, so
other clients can be assessed later.
