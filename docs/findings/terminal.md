# Terminal

What the terminal libraries do and do not do. [ADR 0008](../adr/0008-sessions-and-routes.md#terminal) holds the decision.

## libghostty-vt scope

**libghostty-vt** 1.0.0 was released on 2026-11-06, and 1.0.2 is current. It parses escape sequences and keeps the terminal's state, and offers helpers for keys, mouse, paste, selection, search and a render state. It is MIT licensed, with only permissive dependencies.

It does not draw, read the keyboard or open a PTY, and there is no official AppKit, GTK or Qt widget. The API with which the Ghostty app embeds a full terminal is internal, and its header says it is "not designed for external use". Leyline does not use it.

- Evidence: the [Ghostty repository](https://github.com/ghostty-org/ghostty) at tag `vt-1.0.2` and [Libghostty 1.0](https://mitchellh.com/writing/libghostty-1-0), checked on 2026-12-02.
- Confidence: confirmed (2026-12-02)

## Own drawing is a large amount of new code

**Own drawing is a large amount of new code in each shell** to write, test and maintain. VTE already does this work in the GNOME shell, and the prototype measures the cost there before anything is chosen.

- Evidence: the same pages, read on 2026-12-02. The cost is an estimate until [prototype 16](../prototypes/12-to-16.md#16-terminal-gates-the-terminal-in-adr-0008) measures it in the GNOME and KDE shells.
- Confidence: likely (2026-12-02)
