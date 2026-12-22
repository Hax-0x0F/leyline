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

## A blocking PTY write froze the app

**A large paste to a host that does not read froze the macOS shell.** `PTYProcess.write` wrote to a blocking PTY master on the main thread and looped until the child had taken every byte. Terminal query replies from the PTY queue waited on the same lock. The master is now non-blocking: what the child does not take at once waits in a queue that a write source drains off the main thread, in the order of the calls.

- Evidence: a probe with `forkpty` and a child in raw mode that does not read. A 256 KiB write stayed blocked for more than 3 s with 0 bytes taken. With a reading child it took 0.02 s. `PTYProcessTests.writeToAChildThatDoesNotReadReturnsAtOnce` failed before the change and passes after it, and `queuedWritesArriveInOrder` checks order and that nothing is lost. macOS 27.2, 2026-12-08.
- Confidence: confirmed (2026-12-08). A second suspicion, that terminal replies waiting on the write lock stopped the output drain, was never reproduced. The lock no longer exists.
