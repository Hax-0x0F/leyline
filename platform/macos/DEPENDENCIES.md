# macOS shell dependencies

Every dependency must be compatible with GPL-3.0-or-later
([ADR 0014](../../docs/adr/0014-licence.md)). The Rust core's dependencies are
in [core/DEPENDENCIES.md](../../core/DEPENDENCIES.md). The Swift package uses
only Apple's frameworks and the libraries below.

## Terminal library

The SSH tab's terminal is libghostty-vt with Leyline's own drawing
([ADR 0008](../../docs/adr/0008-sessions-and-routes.md#terminal)).
[scripts/build-vt.sh](scripts/build-vt.sh) builds it from the pinned release
tarballs. It checks each tarball's SHA-256 against the pins in the script and
its minisign signature against the publisher's public key
([scripts/minisign_verify.py](scripts/minisign_verify.py)), then builds
offline, as `PACKAGING-LIBGHOSTTY.md` at the tag describes. Only the static
library and its headers go into `.build/ghostty-vt`; nothing is installed on
the system.

Checked on 2026-12-02 against the release files and
`deps/libghostty-vt-third-party.json` in the source tarball. The licence
column is the SPDX expression given there. Where a library offers a choice
(`OR`), Leyline uses it under MIT or Apache-2.0, which are both compatible
with GPL-3.0-or-later.

| Library | Version | Licence | Use |
|---|---|---|---|
| libghostty-vt | 1.0.2, tag `vt-1.0.2`, commit `573c4a21e02311ae87844af26b6a7a179f82858e` | MIT | linked: parses terminal output and encodes keys |
| highway | 1.2.0 | Apache-2.0 OR BSD-3-Clause | linked into libghostty-vt: SIMD |
| simdutf | 9.0.0 (vendored in libghostty-vt) | Apache-2.0 OR MIT | linked into libghostty-vt: UTF-8 decoding |
| translate_c | 2.0.0 | MIT | linked into libghostty-vt |
| uucode | 0.2.0 | MIT AND Unicode-3.0 | linked into libghostty-vt: Unicode properties and widths |
| wuffs | 0.4.0-alpha.10 | Apache-2.0 OR MIT | linked into libghostty-vt |
| aro | 0.0.0, commit `d0c8c4d9c55daa7ef6e40cf0f630a5b5e900989b` | MIT AND Unicode-3.0 | build only, not shipped |
| Zig | 0.17.1 | MIT | build only: the compiler that builds libghostty-vt |

The build leaves out Kitty graphics (`-Dvt-features=-kitty-graphics`), so the
library has no file or shared memory calls (prototype 16).

## Licence notices

`build-vt.sh` copies the licence files of libghostty-vt and of each library
linked into it to `.build/ghostty-vt/licenses/`, and `run.sh` puts them in the
app bundle at `Contents/Resources/Licenses/`. A build that ships the app must
keep them.

## Updating

Change the version, URL and SHA-256 pins in `build-vt.sh`, take the hashes
from the release's signed `SHA256SUMS`, check the licences in the new
`deps/libghostty-vt-third-party.json`, update this file with the date, and
rerun `scripts/ui-ssh.sh` and the manual terminal checks of prototype 16.
