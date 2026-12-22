# Test environments

Tests use disposable targets and synthetic data. Start with the smallest
environment that can answer the question. **A pass in one environment does not
prove anything about another.**

| Environment | Use it for | It cannot show |
|---|---|---|
| **Unit and contract tests** | schemas, plans, digests, connector rules, interrupted calls | how a real system behaves |
| **Docker** | SSH hosts, reviewed reads, a test Vaultwarden server, fake service APIs, web panels, overlapping networks | the desktop, a different kernel, boot, image-based Linux systems |
| **RouterOS CHR** in a virtual machine | REST, SSH, WebFig and WinBox, plans and rollback, WireGuard peers, two routers with the same address | hardware features, switch chips, wireless |
| **KVM with Windows** | RDP, WinRM and SSH, consoles, restarts, a crash screen, a system with no network | bare-metal firmware and BMC behaviour |
| **KVM with Linux** | boot failures, consoles; Fedora, Silverblue and Bazzite with GNOME or KDE, SELinux, packages, the sandbox | all graphics hardware |
| **Physical Mac** | AppKit, WKWebView, the Keychain, Seatbelt, signing, KeeShare | Linux behaviour |
| **A separate Mac or a disposable macOS virtual machine** | macOS routes, VPN peers, local networks and their permissions. Check the licence first, and whether VPN extensions work in a virtual machine | Linux behaviour; a virtual machine cannot show all real Wi-Fi and network hardware |
| **Physical devices** | only what an emulator cannot show, with consent for that device | |

## Rules

- Each environment has a script to create, reset and remove it, and runs from a known snapshot or pinned image. Cleanup only removes what the script created and marked as its own.
- Labs use an isolated network with no route to real devices. Overlapping ranges exist only inside the lab. Use documentation ranges where the test allows. Management ports listen only on the test host.
- **Scans run only inside isolated lab networks,** never on a real network, also not on one that the tester owns.
- Use throwaway accounts, keys and certificates. Never mount real vaults, SSH directories, workspaces or the host's Docker socket into a test environment.
- Choose the Docker context explicitly, and check that it points to the intended test host. Pin images by digest, and never use a privileged container as a security boundary.
- Record the versions of the host, hypervisor, image and guest, and their architecture. Results from emulation do not replace tests on the native architecture.
- Check the current licence and limits of each image before use, including CHR and Windows. Do not commit images, licence keys or snapshots.

## A test run that ends early

A test run can end with exit code 0 and no summary, and the tests after that
point never start. On 2026-12-15 `swift test` in `platform/macos` did this
for the app's tests: the main run loop of the test process stopped after
`SidebarAccessTests.aDoubleClickOpensTheEntryOpenedLastAndTheFirstAtFirst`,
because the test pressed a sidebar button with `NSButton.performClick`
(the code now sends the button's action instead). The tests that follow it in
the serialized suite did not run, and the check stayed green.
[`scripts/check_test_run.py`](../scripts/check_test_run.py) now runs
`swift test` and the cargo tests of `platform/macos/scripts/check-macos.sh`.
It fails the run when a "Test run started." has no "Test run with N tests"
line, when the tests that ran are not the tests `swift test list` names, or
when a cargo test binary prints no `test result:`. The cargo tests in
`scripts/check.sh` are not wrapped in it yet.

A second case, on 2026-12-22 in CI (run 51051763108, the macOS job): the test
process of the app's tests ended with no summary. The cause was a test that
made an `NSOpenPanel` on a runner without a GUI session, as far as a later run
shows: run 51104163926, without that panel, ran all the tests to the end. The
log of the first run has two ViewBridge errors for the listeners that the first
open panel of a process asks for, and on a Mac with a GUI session the same test
passed. A test makes no file panel. It reads the values that the app applies to
the panel (`PublicKeyPanel.Setup`).

The later run failed one test, of the settings window, with every pane 0 pt
high. It failed the same way in run 51115346701, where the test gave the
window's own sizing a screen of its choice, so the height is lost in AppKit.
The likely cause is that the test ordered the window on screen, AppKit then
held it to the runner's screen (`constrainFrameRect`), and that screen has no
room. This is a hypothesis until a run there passes. A local simulation agrees:
when `constrainFrameRect` returns no height, an ordered window ends 0 pt high,
and a window that is never ordered is not constrained. So a test of a window's
size does not order it on screen. It forces layout with `layoutIfNeeded`, and
its failure message names the window's frame and the machine's screens.

## A text layout that raises

On macOS 27.2 (build 26B123), a text layout with the system's monospaced font
can raise after every holder of that font released it. The terminal tests did
this, and ended now and then. The terminal view now takes its cell width from
the font's glyph, without a layout. A missing GUI session is not the cause.

This raised within 10,000 rounds in each of 35 runs, at 11, 13 and 24 pt, in
a program without tests and without Leyline's code:

```swift
for _ in 0..<100_000 {
    autoreleasepool {
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        _ = ("W" as NSString).size(withAttributes: [.font: font])
    }
}
```

The exception is `NSInvalidArgumentException`, "attempt to insert nil object
from objects[0]", in CoreText's `TAttributes::ApplyFont`.
`NSAttributedString.size()` raised too. Observed on 2026-12-22, each without
an exception:

- the font kept alive outside the pool (10 runs of 100,000),
- Menlo instead of the system's font (5 runs),
- `draw(at:withAttributes:)` instead of `size` (5 runs),
- no pool (1,000,000 rounds),
- the width from the glyph's advance (1,000,000 rounds). It is equal to the
  laid-out width for 20 fixed-pitch families at 18 sizes.

`TerminalStyleTests.viewsMadeOneAfterAnotherMeasureTheirCells` makes and
releases 10,000 terminal views. With the old measuring, the terminal tests
ended with the exception in 30 of 30 runs, and now 30 of 30 passed.

These are hypotheses, not checked:

- CoreText or AppKit keeps something for a font that is gone. The cause inside
  macOS was not found.
- In the app, the same can happen where the font is released and made again:
  before this change when the last terminal tab closed and a new one opened.
  This was not seen in the app.

The connection bar above a session measures a line with the address in this
font. It now keeps the font for the life of the process, as a precaution:
`barsMadeOneAfterAnotherMeasureTheirTargetLine` passed without that too, in 30
of 30 runs of 10,000 bars each. A line that mixes this font with the system's
text font did not raise in the program above either (5 runs of 100,000).

## RouterOS CHR

Run CHR as a virtual machine, not in a container. Use one router for reads and
plans. Use two on separate isolated routes **with the same address** for
identity and route tests. Reset to the snapshot before each write test. Check
CHR's speed limits before judging performance. Use a long-term RouterOS
release. Its documentation is the MikroTik manual, as described in
[AGENTS.md](../AGENTS.md#project).

The [CHR lab](../labs/chr/README.md) creates, tests, resets and removes two
such routers, with QEMU and KVM in rootless Podman. Its README lists what has
and has not been tested. It has no WireGuard or NetBird yet.

With SELinux enforcing, a container may not be allowed to open
`/dev/net/tun`, so it cannot use a TAP device. This was the case on the lab's
Bazzite host on 2026-12-01. The lab uses a virtual Ethernet pair and `socat`
instead. Do not weaken SELinux to use TAP.

## Windows on KVM

KVM needs a Linux host. Near-native speed also needs a guest of the same CPU
architecture: Windows for x86-64 on an x86-64 host, for example. The host can
be remote if it is dedicated to tests. Keep these snapshots:

- a working system, to test RDP, WinRM and SSH,
- **a system with its network off**, where only the console works,
- **a crash screen**, triggered on purpose in the disposable guest, with and without an automatic restart.

Use the last two to test whether a short-lived crash screen is captured, how
many image tokens are used, console control and take-over. Never trigger a
crash on a machine that was not created for the test. A noVNC console in front
of the guest comes closest to the browser consoles of hypervisors.

## Docker

Use a fixed Compose project with its own networks and labels. Good first
services are a Linux host with SSH, two web panels, a test Vaultwarden server
and a fake task service. Containers share a kernel, and on macOS they run in a
Linux virtual machine. **Docker cannot prove macOS behaviour, Linux desktop
packaging or the Claude Code sandbox.** Those need the target system.

## An everyday macOS account

The first macOS tests may use an everyday account if that is all that is
available, but only the **safe subset**:

- throwaway KeePassXC databases, in a separate profile that is confirmed not to open the everyday one. KeePassXC allows one instance per account, so the user closes it first. If separation cannot be confirmed, the test waits.
- Claude Code sessions for login, resuming, MCP, images, background results and the classifier, with synthetic data and harmless fake tools only.
- **No escape tests, no tests of routes, VPNs or local networks, and no changes to the user's settings.** Nothing may aim at a real key, vault, socket or keychain item.

Before each run, the user reviews the command and approves any use of their
subscription. This subset **does not count as a pass for prototype 1**.
Security tests need a separate account or machine without real secrets.

## GUI loops of the macOS Debug app

The GUI loops (`platform/macos/scripts/ui-*.sh`) start the Debug app only
through `ui.sh launch`. That command first runs
[`launch-guard.sh`](../platform/macos/scripts/launch-guard.sh), as
[ADR 0027](adr/0027-approvals-in-herdr-gui-loops.md) decides. The guard
refuses a launch without `--logins-state` or `--open`, a path outside
`platform/macos/.build/ui` and `$TMPDIR/leyline-ui-*`, a path in `~/.ssh`, a
vault file and any argument it does not know. `ui.sh settings-map-kdbx`
accepts only the synthetic vault fixtures. `ui.sh` then adds `--ui-test`, and
with it the app refuses to start without `--logins-state` and stops before any
login keychain call. `test_launch_guard.py` checks this in
`check-macos.sh` and needs no GUI session.

## A separate macOS account for prototype 1

The full macOS tests run in a separate account on a Mac. **It exists, and
Claude Code is signed in there. Each run of tests and use of the subscription
needs the user's consent.**

- It is a standard account without administrator rights. It has no real data, keys, vaults or Apple Account, and **does not use shared dotfiles**. Otherwise, a test of its settings could change other accounts.
- It is still the same system. Before any test, check which files, services, sockets and network connections of other accounts it can reach. Stop if it can reach anything real. Never test or change managed settings there.
- **Most tests can run over SSH, so the user can stay signed in to their own account.** Each Claude Code session under test starts in a normal terminal outside herdr, where a person answers its prompts. It can also start in the pseudo-terminal of the driver below. Agent forwarding is off, and the SSH key is used only for this account.
- Tests need an interactive session. `claude -p` does not replace it, because it skips the workspace trust dialog, for example.
- Some tests, such as the Keychain and Apple Events, may need the account's own graphical session. Fast user switching is enough, and the user's own account stays signed in. Over SSH, Claude Code may also store its login differently. Record SSH and graphical results separately: **one does not prove the other.**
- Remove the account only with the user's consent. Before that, sign out of Claude Code there.

A person always does these parts, by hand:

- creates the standard account, and enables SSH for it with a key made only for that account,
- signs in to Claude Code there,
- runs the graphical part of the tests, with fast user switching: the Keychain, Mach services and Apple Events rows of test 16, and a login that Claude Code stores in the Keychain ([prototype 1](../prototypes/01-claude-session/docs/isolated-setup.md#a-separate-macos-account-over-ssh)).

**The tests over SSH may be driven by the coordinator agent instead of a
person** (decided on 2026-12-02), with the user's consent for each run of
tests:

- **The driver is a script that owns its own pseudo-terminal and runs the SSH client in it:** [`driver.py`](../prototypes/01-claude-session/docs/isolated-setup.md#the-driver) in prototype 1's kit. It never uses a herdr pane, tmux or another multiplexer, so that no other process can type into the session under test.
- It uses the same SSH options as a person: no agent or X11 forwarding, no connection sharing, and `IdentitiesOnly`.
- It answers the prompts of the session under test **only in the test account, and only as the test's written steps say**. A prompt that the steps do not cover stops the test, which is recorded as INCONCLUSIVE.
- It records the screen text that the steps ask for.
- It is only for this account. It never drives a session in an everyday account, so the safe subset stays with a person.

Tests 2 and 13, and the rows of test 16 that neither part covers, still need
a disposable system.
