# Changelog

Notable changes per release, in the format of [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
`scripts/release.sh` drafts each section from the commits and a person edits it.

## [0.1.0] - 2026-12-08

The first release, for macOS 26 and later. It is not notarized: the release notes say how to check the download and open it.

### Added

- Workspaces in a folder, which may be a git repository, browsed by space, resource and access entry.
- SSH, Telnet, SFTP and VNC in tabs, with host key checks that show the key's type and size.
- Web panels in tabs, with certificate checks and logins filled only into the form they belong to.
- Logins from KeePassXC and Bitwarden or Vaultwarden. A secret goes only to the target it was approved for, and each login is approved once per resource. Emergency access asks every time.
- Notes in Markdown: editing, drafts kept across restarts, conflict detection, links to resources and other notes, and fixing broken or out-of-date links.
- English and Polish.

### Known limits

- Quick unlock with Touch ID is off in this build.
- RDP, and editing resources and access entries in the app, come in later releases.
