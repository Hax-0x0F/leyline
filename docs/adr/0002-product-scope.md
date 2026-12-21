# 0002: Product scope

- Status: accepted
- Date: 2026-12-01
- Note: proposed ADRs extend this scope: [connectors, including task services](0011-connector-hub.md), [views that Claude can see and use](0012-shared-views.md), and [pi for models of other providers](0031-pi-for-other-models.md), which would change the non-goal about providers.

## Decision

Leyline holds **connections and the knowledge of how to do things**.

- **Manual MVP:** resources, web, SSH, SFTP and Telnet in the terminal, RDP, VNC in the system's viewer, notes, procedures, search, secrets, routes, and shared workspaces.
- **Claude MVP:** scoped Claude Code sessions, device reads, reviewed new and updated entries (including vault items), and approved device changes.
- **General purpose, for single users and teams.** The top-level unit is a *space*, such as a lab, a site or an organisation. The model assumes no business structure.
- **Existing automation stays.** Ansible, OpenTofu and similar tools remain the source of truth for configuration. Procedures link to them.

### Non-goals

A server of our own, distribution through app stores, Windows, mobile apps, monitoring,
and configuration management. Our own agent loop and providers other than
Anthropic were non-goals of the MVP until 2026-12-21, when
[ADR 0034](0034-own-agent-loop-over-an-api.md) added both. The gateway speaks
standard MCP, so other clients can be assessed later.

## Changed on 2026-12-02

By the maintainer's decision of 2026-12-02, **WinBox left the manual MVP** and
comes later. **SFTP, Telnet and VNC entered it**, each in a small form:

- **SFTP** opens the system's OpenSSH `sftp` in the terminal tab, with exactly the SSH tab's host key checks, login methods and validation. A graphical file browser stays in phase 6.
- **Telnet** opens in the terminal tab with a small Telnet client of Leyline's own, because macOS has none. It is plain text: a person agrees before each connection and types every login. Leyline never fills in or stores a Telnet password.
- **VNC** opens in macOS Screen Sharing, outside Leyline and for a person only, with no user name or password in the link. An embedded viewer stays in phase 6, after a licence check of its library.
