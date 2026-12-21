# macOS: the terminal's look

Part of [Leyline for macOS](../README.md). The tab around the terminal is in
[SSH tab](ssh-tab.md).

The terminal has a light and a dark palette, SF Mono at 13 pt and a margin of
10 by 6 points around the text
([ADR 0033, section 7](../../../docs/adr/0033-main-window-layout-and-look.md#7-the-terminal-has-a-look-and-settings)).
**Settings › Terminal** (⌘,) changes three things, and open terminals change
at once:

- **Theme:** follow the system (the default), light or dark.
- **Font:** SF Mono or an installed fixed-pitch family. A saved font that is
  no longer installed shows as SF Mono.
- **Size:** 8 to 48 pt, in steps of 1.

With macOS's **Increase Contrast** on, or in a high-contrast appearance, the
terminal shows the core's variant of the light or dark palette, also when the
theme is forced. Open terminals change at once. The variants are fixed and
never stored: they take the place of the stored palettes, also of one edited
by hand in the preferences.

The palettes, the font and the size are the core's
[terminal settings](../../../core/docs/library.md#terminal-settings), kept as
its JSON in the app's preferences. The theme is a second preference of this
shell, because the core's format has no field for it. Neither is ever in a
workspace. Colours that a program sets itself win over the palette.

Limit: colours 16 to 255 and colours that a program sets itself have no
Increase Contrast variant.
