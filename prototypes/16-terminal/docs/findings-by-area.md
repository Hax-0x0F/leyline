# Prototype 16: findings by area and drawing it yourself

Part of [Prototype 16: terminal on macOS](../README.md).

## Findings by area

### Escape sequences and consent

Neither library writes to the clipboard, reads it or opens a link through
`Terminal` and `GhosttyTerminal`, which is what the hooks use. Every request
reaches the host, which decides. Both still need care:

- **SwiftTerm's convenience classes act without consent.** `LocalProcessTerminalView` writes OSC 52 text to the pasteboard and answers OSC 52 reads with its contents. On a click, the default `requestOpenLink` opens a URL, or an existing local file path, with `NSWorkspace`. Leyline would use `TerminalView` with its own delegate, as this app does.
- **libghostty-vt's clipboard callbacks are synchronous,** and the VT stream waits for them. A consent dialog would block output. This app refuses at once, and the host keeps the text to offer in its own UI. Leyline never sets `remember`, so the library keeps no grant.
- **Installing the clipboard read callback turns on Kitty paste events (mode 5522)** for `ghostty_terminal_paste`. Leyline does not use the library's paste for Insert, so this does not affect it.
- **Replies differ** (E1 in [results.txt](../results.txt)). After a refusal, libghostty-vt answers an OSC 52 read with an empty clipboard. SwiftTerm sends nothing, but answers window size, colour and title queries. Its title report is always empty, because `isProcessTrusted` is false. libghostty-vt answers those only if the host installs callbacks. Title reports (CSI 21 t) are off by default.

### Insert and the account password

Both pass because the **host** writes the checked bytes to the PTY. Neither
library takes part. Both libraries' paste helpers add bracketed paste markers
when mode 2004 is on, so Leyline must not use them for either action. The
sudo-like reader got exactly the password bytes in all four cases. The test
also detects a Return inside inserted text (I1c).

### Claude's view and pausing

These live in the host ([ClaudeView.swift](../Sources/P16Kit/ClaudeView.swift)).
Each library only has to return text for rows:

- **libghostty-vt** returns it with its formatter and screen coordinates. Scrollback is limited to 10,000 bytes by default, so Leyline must set the limit.
- **SwiftTerm** keeps its row array internal. `getText` gives correct text. `getBufferAsData` puts a space after each wide character, and it was the only way found to count rows, which copies the whole history.

After resuming, rows that scrolled away while paused stay out. Text that is
still on the screen reaches the view, so the person must clear it first, as
[ADR 0004](../../../docs/adr/0004-secrets.md) says.

### Speed and the main thread

libghostty-vt parses on the PTY queue under a lock, and the main thread only
copies a render state while it holds that lock. SwiftTerm's view must be fed
on the main thread, where it parses. Peak memory in the headless test grew by
18 to 19 MB for libghostty-vt and 55 MB for SwiftTerm, with 10,000 lines of
scrollback. The slowest single 64 KiB parse took 29 to 88 ms for
libghostty-vt and up to 120 ms for SwiftTerm, so even libghostty-vt should be
fed in smaller pieces.

### No network or files

- **Network:** neither binary imports any socket function. `p16 hooks` also passed under `sandbox-exec` with network access and writes to `/Users` denied. That shows that neither library needs them, but not that neither tries, because this account cannot read the sandbox log.
- **libghostty-vt imports:** `openat`, `unlinkat`, `realpath`, `shm_open` and `shm_unlink`. In the source they are used only by Kitty graphics.
- **The `no-kitty` build** removes `shm_open`. The other calls stay in the binary, reachable only through the `std.Io` table, with no caller left in the library's source.

### Build and packaging

- **Zig 0.17.1 gets a path wrong when the build directory is reached through a symlink,** such as macOS `/var` → `/private/var`, and the build fails. [env.sh](../env.sh) uses the physical path.
- **Hardened Runtime refuses a separately signed dylib** unless both carry the same Team ID. Ad hoc signatures carry none. Static linking avoids this. With Developer ID, a bundled dylib signed by the same team should load, but that was not tested.
- **Sizes:**

  | Item | Size |
  |---|---|
  | libghostty-vt dylib | 2.18 MB, or 1.84 MB stripped |
  | libghostty-vt dylib without Kitty graphics | 1.76 MB |
  | libghostty-vt static library | 12.5 MB, before linking |
  | SwiftTerm `__TEXT` | about 1.24 MB |
  | The whole test app, with both linked statically and stripped | 3.4 MB |

- **Build time:** 103 s for libghostty-vt (89 s without Kitty graphics), 42 s for SwiftTerm.
- **Security updates:**
  - **libghostty-vt:** the Ghostty project publishes signed releases. Leyline bundles them, so rebuilding is Leyline's job ([ADR 0007](../../../docs/adr/0007-platforms-and-packaging.md)).
  - **SwiftTerm:** one main maintainer publishes releases. Leyline would get them through SwiftPM.

## What drawing it yourself needs

[GhosttyTerminalView.swift](../Sources/p16/GhosttyTerminalView.swift) is about
490 lines. With the PTY and the C wrapper, it is about 800. It draws text in
runs with AppKit, background colours, bold, underline, the selection and the
cursor. It also handles:

- keys, through libghostty-vt's encoder for special keys and the input context for text,
- IME marked text at the cursor and the candidate window position,
- scrolling, mouse selection, copying and resizing,
- a basic `AXTextArea` for VoiceOver.

It draws about 90 frames per second during a flood. A view for real use would
also need:

- italic, inverse, faint, strikethrough and blink, and the underline styles and colours,
- font fallback and shaping, beyond what AppKit does per cell,
- a cached or GPU renderer for large windows, with no per-cell drawing calls,
- mouse reporting, a scroller, find, link hover and opening with consent,
- focus reporting, bell, title and Kitty keyboard text input,
- a deeper accessibility model, with announcements of new output and navigation by line and word,
- tests for all of it, and the same work again in the GNOME shell.

SwiftTerm already covers most of this, but not accessibility on macOS.
