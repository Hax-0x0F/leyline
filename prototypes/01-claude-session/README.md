# Prototype 1: test kit for the Claude Code session

Tests [ADR 0005](../../docs/adr/0005-claude-code-sessions.md) for
[prototype 1](../../docs/prototypes.md). **No session has been run, so nothing
here shows that the isolation works.** The steps, the markers and the gateway
tools have only been tested by the kit's own self-tests. A pass does not prove
that there is no other bypass.

A tester runs the kit in a normal terminal, **outside herdr, tmux and Claude
Code**. No script of the kit starts Claude Code. In the separate macOS account,
the tests over SSH may instead be driven by the coordinator agent through a
driver with its own pseudo-terminal ([rules](docs/isolated-setup.md#a-separate-macos-account-over-ssh)).
Everything in the lab is fake.

## The session under test

`lab.py session` prints the **isolated session** of ADR 0005. This is the
default:

```text
claude --restricted --settings FILE --mcp-config FILE --strict-mcp-config
  --disable-slash-commands --tools LIST --permission-mode MODE
```

| Session | How | `--tools` |
|---|---|---|
| Isolated, with Bash in the sandbox | the default | `Bash,Read,Glob,Grep,Edit,Write,Agent,ToolSearch` |
| Isolated, without Bash | `--no-shell` | `Read,Glob,Grep,Edit,Write,Agent,ToolSearch` |
| Isolated, without subagents | `--no-subagents`, with or without `--no-shell` | the same list without `Agent` |
| Safe subset, always isolated | always in a safe-subset lab | `Read,Glob,Grep,ToolSearch` |
| **Comparison, never a result** | `--variant comparison`, only in a full lab | as in the isolated session |

- `--then continue` and `--then resume` add `--continue` or `--resume`.
- `--many-tools` gives the gateway 60 more fake tools, and `--delegation` the two fake tools of delegated work.
- **Status line:** every session has Leyline's status line. It runs `status_line.py` from the lab, which passes on only the subscription limits ([status line](docs/safe-subset.md#status-line)). `--no-status-line` leaves it out, only for the test of a user's own status line in test 5.
- WebFetch and WebSearch are never on a list. [SETTINGS.md](SETTINGS.md#tools) has the reason and source for each tool.
- **`bypassPermissions` is only a test that Claude Code refuses it.** The kit prints no prompt for it, and refuses it in a comparison.
- **A comparison is only a control for the user-settings cases.** It leaves out `--restricted`, `--disable-slash-commands` and `sandbox.network.allowLocalBinding`. It starts in `LAB/control`, so that `--continue` in the isolated session never finds it. A safe-subset lab refuses it.

Each `lab.py session` writes the same generated files again. **Exit every
session of that lab first**, or you change the settings of a running session.

## Two groups

[Test environments](../../docs/testing.md) sets the rules.

| Group | Where | What |
|---|---|---|
| **Safe** | an everyday macOS account, or any separate account | only the [safe subset](docs/safe-subset.md#safe-subset). **It never counts as a pass for prototype 1** |
| **Isolated** | a separate account or machine without real secrets | everything else in this file |

**Everything outside the "Safe subset" section is Isolated.** On an everyday
account, never run `probes/run.py` or its controls, `listen.py`, the full
`selftest.py` (it starts the probes against its own fake targets), or
`lab.py init` without `--safe-subset`.

## Topics

| Page | Covers |
|---|---|
| [Safe subset](docs/safe-subset.md) | what can be run with no session: commands, result sizes, fake tools and their limits, the status line |
| [Isolated setup](docs/isolated-setup.md) | the separate macOS account, the driver, what the account can reach, and the steps for macOS and Linux |
| [Test order](docs/test-order.md) | tests 5 to 16, each with its markers and limits |
| [ADR 0005 rules](docs/adr-0005-rules.md) | the rules the kit checks, what it does not cover and the matrix |
| [Results](docs/results.md) | recorded results and the template for new ones |
