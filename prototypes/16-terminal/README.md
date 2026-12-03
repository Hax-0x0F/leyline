# Prototype 16: terminal on macOS

Compares **libghostty-vt** (the first candidate) with **SwiftTerm** (the
fallback) as the terminal of the macOS shell, against the tests of
[prototype 16](../../docs/prototypes/12-to-16.md#16-terminal-gates-the-terminal-in-adr-0008).
It is a **throwaway test app**, not the shell, and nothing in
`platform/macos/` changed.

Every "server" is a synthetic shell script on a local PTY
([server/](server/)). There is no SSH, no host and no device. Passwords and
clipboard text are synthetic.

## Status and recommendation

**Neither candidate passes prototype 16 yet.** The first candidate that
passes is used, so libghostty-vt stays first.

- **libghostty-vt** passed every automated test on this Mac, including the
  ones that its own drawing in this app has to meet. What blocks a pass:
  1. **The tests that need a person or root are not done:** a real IME
     with candidate windows, dead keys on real layouts, VoiceOver, two
     displays, and `fs_usage` ([MANUAL.md](MANUAL.md)).
  2. **No newer minor version exists to test against.** 1.0.2 is current.
  3. **Its README still says the API signatures are "in flux".** Its
     stability page promises a stable ABI across 1.x.
  4. **Leyline would write and maintain the view itself.** The minimal view
     here is about 490 lines and has gaps ([below](docs/findings-by-area.md#what-drawing-it-yourself-needs)).
     Whether to take on that code is a decision for the maintainers.
- **SwiftTerm 1.21.0 fails as shipped:**
  1. **VoiceOver gets nothing.** The macOS view is not an accessibility
     element, and SwiftTerm 1.99.5 is the same.
  2. **It parses on the main thread.** 50 MB of logs stalled the main
     thread for 2.0 s.
  3. **It is about 27 times slower** on logs.
  4. **Option is Meta by default,** so Option-A on Polish Pro sends
     Escape and "a" instead of "ą".

  The last one is a setting. The first two need Leyline's own code: a
  subclass that adds accessibility, and feeding the view in small pieces.
  Neither was tried. SwiftTerm 2.0 is also on the way with a new API, so the
  1.x API would need a migration.

Recommendation: run the manual tests on libghostty-vt next, and decide on
the size of the drawing code from the gaps listed below. Fall back to SwiftTerm only if libghostty-vt fails
them. In that case, accessibility and main-thread work need their own tests.

## Run it

macOS on arm64 only. Nothing is installed on the system.

```sh
prototypes/16-terminal/run.sh setup      # fetch.sh, then build-vt.sh
prototypes/16-terminal/run.sh hooks      # headless tests, both candidates
prototypes/16-terminal/run.sh bench 200  # parse speed, each in its own process
prototypes/16-terminal/run.sh app        # window: libghostty-vt left, SwiftTerm right
prototypes/16-terminal/run.sh app --selftest
prototypes/16-terminal/package-app.sh    # app bundle, Hardened Runtime, hooks inside it
```

- [fetch.sh](fetch.sh) downloads into `.vendor/downloads/`, which Git ignores. It checks each file's SHA-256 against its pin and its minisign signature with [minisign_verify.py](minisign_verify.py), and only then unpacks it.
- Unpacked trees and all build output go to `$P16_WORK`, by default `$TMPDIR/leyline-p16`, outside the checkout ([env.sh](env.sh)). `scripts/check.sh` also scans files that Git ignores, through yamllint and `gitleaks dir`. Third-party sources hold YAML and test keys, which fail those checks.
- [build-vt.sh](build-vt.sh) builds libghostty-vt as its packaging guide describes: the source tarball, the dependency tarball as `--system` (no fetching), a new empty Zig cache, `ReleaseFast` and the baseline CPU. `build-vt.sh no-kitty` leaves out Kitty graphics.
- `scripts/check.sh` neither builds nor runs any of this, so Linux CI skips Swift and Zig.

[results.txt](results.txt) holds the output of the last runs.

## Versions and sources

All checked on 2026-12-02, on macOS 27.2.1 (arm64) with Xcode 27.2 and
Swift 6.4.2.

| Part | Version and pin | Where it comes from | Licence |
|---|---|---|---|
| libghostty-vt | **1.0.2**, tag `vt-1.0.2`, commit `573c4a21e02311ae87844af26b6a7a179f82858e`. The tag is annotated and PGP-signed, and GitHub shows it as verified. | Repository: <https://github.com/ghostty-org/ghostty>. It is not archived, was last pushed on 2026-12-01, and nothing in its README says that it moved. Tarballs: `release.files.ghostty.org/libghostty-vt/1.0.2/`, signed with minisign key `RWQlAjJC23149WL2sEpT/l0QKy7hMIFhYdQOFy0Z7z7PbneUgvlsnYcV`. `SHA256SUMS` and both tarballs verified. | MIT |
| Zig | **0.17.1**: libghostty-vt 1.0.x needs 0.17.x (`minimum_zig_version = "0.17.0"`) | `https://ziglang.org/download/0.17.1/zig-aarch64-macos-0.17.1.tar.xz`, SHA-256 `75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d`. minisign key `RWSGOq2NVecA2UPNdBUZykf1CCb147pkmdtYxgb3Ti+JO/wCYvhbAb/U` checked. Homebrew not used. | MIT. A build tool, not shipped. |
| SwiftTerm | **1.21.0**, the latest release of the 1.x API (branch `v1.x`), commit `222bb3b8dfeeb64ebc37873f5564e5fd241fcbb5`. The tag is lightweight and unsigned. Pinned `exact:` and in [Package.resolved](Package.resolved). | <https://github.com/migueldeicaza/SwiftTerm>. `main` carries the 2.0 API as pre-releases 1.99.x (1.99.5 on 2026-12-01). | MIT, including the xterm.js code it derives from |

libghostty-vt's dependencies come from the project's own manifest,
`deps/libghostty-vt-third-party.json`. A licence file was found in each
package:

| Dependency | Version | Use | Licence |
|---|---|---|---|
| highway | 1.2.0 | linked | Apache-2.0 OR BSD-3-Clause |
| simdutf | 9.0.0 (vendored) | linked | Apache-2.0 OR MIT |
| translate_c | 2.0.0 | linked | MIT |
| uucode | 0.2.0 | linked | MIT AND Unicode-3.0 |
| wuffs | 0.4.0-alpha.10 | linked | Apache-2.0 OR MIT |
| aro | 0.0.0 (commit `d0c8c4d9`) | build only | MIT AND Unicode-3.0 |

All are compatible with GPL-3.0-or-later ([ADR 0014](../../docs/adr/0014-licence.md)).
Their notices must ship with a build. SwiftPM also resolves
`swift-argument-parser` 1.8.2 (Apache-2.0) for SwiftTerm's own tools. It is not linked
into the SwiftTerm library.

## Results

PASS and FAIL apply to this Mac only. NOT TESTED means that nothing was
measured. The ids are the ones in [results.txt](results.txt).

| Test | libghostty-vt | SwiftTerm |
|---|---|---|
| API: released version | PASS: 1.0.2, signed tag | PASS: 1.21.0 |
| API: stated stability promise for every call used | PASS, with a conflict: the [stability page](https://lib.ghostty.org/vt/1.0.2/stability.html) promises a stable C ABI across 1.x, with additions only and ABI checks in CI, but the README at the same tag says "the API signatures are still in flux". Only documented `ghostty_*` calls are used. | FAIL: no written promise found. The 2.0 API replaces 1.x, with a migration guide. |
| API: a newer minor version still works | NOT TESTED: no newer minor exists | NOT TESTED |
| Licence, every bundled dependency | PASS | PASS |
| Offline build from signed sources, pinned toolchain | PASS: minisign checked, `--system`, empty cache, 103 s cold | NOT TESTED offline. SwiftPM fetches the Git tag, which is pinned but unsigned. Clean release build: 42 s. |
| Signed app with Hardened Runtime | PASS when linked statically, signed ad hoc (`flags=0x10002(adhoc,runtime)`), with the hooks passing inside the bundle. The ad hoc-signed dylib was refused ("different Team IDs"). | PASS: linked statically into the same app |
| Developer ID, notarization, RPM, Linux | NOT TESTED | NOT TESTED |
| Speed: parse (headless, 200 MB, 200x50) | PASS: logs 300 MB/s, 1 MB lines 95 MB/s, full-screen 388 MB/s | logs 11 MB/s, 1 MB lines 15 MB/s, full-screen 145 MB/s |
| Speed: app, 50 MB through the PTY (S1) | PASS: 0.8 s, about 92 frames per second, longest main-thread stall 11 ms | FAIL: 3.5 s, 3 frames, longest main-thread stall 2.0 s |
| Input: text, a dead key composition, Polish, Japanese and Chinese composition through `NSTextInputClient`, exactly once (K1) | PASS: this app's view | PASS |
| Input: Option layouts, such as Option-A for "ą" on Polish Pro (K3) | PASS | FAIL by default (sends Escape and "a"). PASS with `optionAsMetaKey = false`. |
| Input: real IME with candidate windows, compose, real dead keys | NOT TESTED: needs a person ([MANUAL.md](MANUAL.md)) | NOT TESTED |
| Accessibility: screen, cursor and selection exposed (A1) | PASS: this app's view is an `AXTextArea` with the screen as its value, the cursor and the selection | FAIL: not an accessibility element at all. It only posts change notifications. |
| Accessibility: VoiceOver and keyboard-only use | NOT TESTED: needs a person | NOT TESTED |
| Resizing: reflow (R1), resize during output (S1), fuzz with resizes (E2) | PASS | PASS |
| Scaling: two displays, fractional scaling; light and dark | NOT TESTED. Both draw at scale 2.0. Both keep their own colours in dark mode, which the host sets. | NOT TESTED |
| Grapheme clusters (V2) | PASS with mode 2027 set as the default by the host. The library's default gives emoji sequences 4 to 6 cells. | PASS |
| Escape sequences: clipboard writes and reads reach only the host (C1, C2) | PASS | PASS |
| Escape sequences: links are data, nothing opens (L1) | PASS | PASS |
| Escape sequences: every reply recorded, no title or clipboard echoed back (E1) | PASS | PASS |
| Escape sequences: broken and fuzzed input (E2) | PASS | PASS |
| Insert: one line, without Enter, bracketed paste on and off (I1, I1c) | PASS | PASS |
| Insert account password: exact bytes to a sudo-like reader, no markers, view paused first (I2) | PASS | PASS |
| Claude's view: screen and new text as text, wide characters, combining marks, wrapped lines; history only with consent (V1) | PASS | PASS |
| Pausing (P1) | PASS | PASS |
| No network or files: Kitty file, temporary file and shared memory refused, nothing read or deleted (F1) | PASS | PASS |
| No network or files: imports and source | PASS: no socket calls. File and shared memory calls appear only in Kitty graphics, off by default. | PASS: the same media, off by default (`localMediaPolicy = []`) |
| No network or files: `fs_usage` | NOT TESTED: needs root | NOT TESTED |

## Not covered

- Everything in [MANUAL.md](MANUAL.md).
- Other Macs, Intel Macs and older macOS versions.
- An SSH session, which phase 3 tests.
- Fractional scaling on Wayland, which is not a macOS test.

## Topics

| Page | Covers |
|---|---|
| [Findings by area](docs/findings-by-area.md) | escape sequences and consent, Insert, Claude's view, speed, network and files, build and packaging, and what drawing the terminal yourself needs |
