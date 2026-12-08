# Changelog

Notable changes per release, in the format of [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
`scripts/release.sh` drafts each section from the commits and a person edits it.

## [0.2.0] - 2026-12-08

Editing in the app. A new user can now build a workspace without another tool.

### Added

- Add and edit spaces, resources and access entries in their tabs. A save changes only the fields that were edited and keeps the file's comments and layout.
- Open and save a `.leyline` file: notes, spaces and resources in one file, with its backups. An older backup opens only as a copy.
- Git workspaces: commit, pull and push from the workspace's git window, with the git program you choose. Each push is approved on a sheet that shows where it goes and what leaves. Conflicts are resolved in the app.
- A broken note link offers the rename that git recorded.
- The SSH session details show the negotiated key exchange.

### Fixed

- Git operations stop when a repository's config could send data to a place the push sheet does not show, and at a changed host key of a remote.
- Typing into a terminal no longer blocks the window while the connection is slow.
- The SSH password prompt names the host instead of the key alias.
- Edits and saves that a change on disk could lose or duplicate.

### Known limits

- Quick unlock with Touch ID is off in this build.
- A `.leyline` file encrypted with age is refused; optional encryption comes later.
- RDP comes in a later release.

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
