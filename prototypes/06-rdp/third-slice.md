# Prototype 6 on macOS: the third slice

Part of the kit in [README.md](README.md): reconnection, ending a session,
the removed drive, `FREERDP_PREFIX`, and the unattended live run. The last
automated run is in [results.md](results.md). RD Gateway and the link
profiles come in the next slice.

## Reconnection

As decided on 2026-12-08 ([prototype 6](../../docs/prototypes/6-to-11.md#6-rdp-and-helper-isolation),
"Reconnection"). With `--reconnect`, after a lost link the helper makes up
to 5 attempts, 1, 2, 4, 8 and 8 s apart (`--reconnect-delay-ms` sets the
first wait). It reconnects only when the server sent no reason of its own:
`freerdp_error_info` is 0. A logoff or an administrator's disconnect sends
one, and the Windows client does not reconnect after it either.

Each attempt:

1. The helper asks the app for a socket (`socket_needed`). The app opens
   it within 5 s or answers without one, and then the attempt fails as a
   network failure.
2. `freerdp_reconnect` runs the whole connection sequence. TLS calls
   `VerifyX509Certificate` again, so the identity is checked in every
   attempt.
3. CredSSP asks `AuthenticateEx`, because the helper cleared the password
   in FreeRDP's settings after the last connection. The helper asks the app
   (`password_needed`) only if the certificate matched in this attempt. The
   app's `Reconnector` passes the password it holds only if it saw the
   same match, and refuses otherwise.

The attempts stop at once on a changed identity (exit 11, no password
sent), a refused login (exit 12: the same password is never tried again),
or an app that holds no password (exit 12). After the fifth failure the
helper ends with exit 15 (`reconnect_failed`). In each case the `ended`
event carries `needs_person`, and the window asks "Connect again?". The
app drops the password when the session ends in any way.

The app's sockets get TCP keepalive with FreeRDP's own defaults (5 s idle,
every 2 s, 3 probes, read from `freerdp_settings_new` of 3.34.0 on
2026-12-08). The helper's `TCPConnect` replaces FreeRDP's connect, so the
app sets them. Without them, an idle session notices a silent outage only
when it next sends.

## Ending a session

`quit` on the helper's standard input, or `Session.end` in the app: the
helper leaves its loop, calls `freerdp_disconnect` and exits with 0. The
synthetic server saw the connection close at once (E1). The app then removes the helper's folder and drops the
password. RDP has no client request to sign out, so the Windows session
stays disconnected, as after the Windows client's Disconnect. The server's
own policy for disconnected sessions, or a sign-out inside the session,
ends it. The unattended run signs the test user out with `logoff`.

## The removed drive (R9 and R10)

In FreeRDP 3.34.0, a server request for a device id that rdpdr no longer
knows ends the session (second-slice.md, R9). `DEVMAN`, `DEVICE` and `IRP`
are public in `<freerdp/channels/rdpdr.h>` (3.34.0, Homebrew, read on
2026-12-08). So the helper:

- registers its own add-in provider, which returns FreeRDP's entries except
  the drive's `DeviceServiceEntry`. It wraps that one and keeps
  `DEVICE_SERVICE_ENTRY_POINTS.devman`.
- after `RdpdrUnregisterDevice`, adds a stand-in `DEVICE` under the removed
  id to `devman->devices` (`ListDictionary_Add`, key = the id). Its
  `IRPRequest` answers every request with `STATUS_ACCESS_DENIED` and the
  reply's fields at zero, and a close with success.
- removes the drive from the settings' device list, so a reconnection does
  not announce it again (R10).

Without the switch, a reconnection announces the drive again (R11):
FreeRDP's rdpdr sends its drives once the server sends User Logged On
(`rdpdr_main.c`, `device_announce`, 3.34.1, read on 2026-12-08). The helper
needs nothing for that.

### The drive needs rdpsnd (decision of 2026-12-09)

Against Windows Server 2025 the drive never appeared in the live runs of
2026-12-08: Windows sent rdpdr no Server Announce. With the static `rdpsnd`
channel joined, as FreeRDP's own clients always do next to rdpdr, it did
([finding](../../docs/findings/rdp.md#windows-starts-drive-redirection-only-with-rdpsnd)).
So the helper joins `rdpsnd` with FreeRDP's `fake` backend, which plays
nothing, whenever the drive is on, and never otherwise (`channels.rs`,
`fake_audio`). The app's FreeRDP build keeps rdpsnd with only that backend
([platform/macos/freerdp](../../platform/macos/freerdp/README.md)). Tests:
R13, a session with the drive names `rdpdr` and `rdpsnd` in its MCS
Connect Initial (the synthetic server logs it). R14, one without it names
no `rdpsnd`. R12, the drive is still announced with it.

FreeRDP's log goes to the helper's standard error (`main.rs`,
`log_to_stderr`). Through standard output, WLog's default for INFO and
DEBUG, a buffered pipe held its lines until the helper exited, so the app
missed them (R12 failed). The live run keeps rdpdr's and rdpsnd's lines in
the events file and sums them up in V15b.

The offsets come from the headers through `build.rs`, and `ffi.rs` checks
the struct sizes. The stand-in relies on FreeRDP's layout of
`devman->devices`, which is not a documented API: a FreeRDP update can break
it, and the R9 test would then fail.

## FREERDP_PREFIX

`FREERDP_PREFIX=<folder> ./run.sh` builds the helper against the FreeRDP
in that folder, as [platform/macos/freerdp](../../platform/macos/freerdp/README.md#contract-for-the-kit)
asks: `build.rs` sets `PKG_CONFIG_LIBDIR` to its `lib/pkgconfig`, so no
`.pc` file of Homebrew's is seen, links with an rpath to `lib`, checks that
pkg-config found `freerdp3` there and fixes the folder at build time. The
synthetic server and `winpr-hash` need `libfreerdp-server3`, which that
prefix leaves out, so they keep Homebrew's FreeRDP (changed in the fourth
slice: before, the server was built against both). `helper.sb` names `@LIBROOT@`, which the helper replaces with it, so
the sandbox reads that folder instead of `/opt/homebrew`. Libraries that
the prefix links from elsewhere are then outside the sandbox, and the
helper fails where it first reads one.

## The unattended live run

```sh
./run.sh live-all --host <host> --user <user> --fingerprint <sha256> \
  --ssh <ssh target> [--outage shutdown|pf] [--big] [--only session,clipboard]
```

Run it in a normal terminal, not in herdr: it refuses to start when
`HERDR_ENV=1`. It reads the password once, without echo, or as the first
line of standard input. It writes the password from one `bytearray` to the
standard input of each RdpProbe it starts, and zeroes it at the end. It
runs each check below, prints each result, and replaces the Live checks
section of [results.md](results.md). The section names no host, address,
account or fingerprint. The logs stay in `$TMPDIR/leyline-p6-live-all.*`
until you remove them: each RdpProbe's event lines, without frames, in
`probe-<name>.events`, its standard error in `probe-<name>.log`, and each
SSH call with its start, length and exit code in `ssh.log`. A call that
does not end in time fails with its name. Short reads and task starts are
tried again (a start with the same nonce never runs a task twice). An
SSH logon of the test user can hang while an RDP logon or sign-out of the
same user runs. So after a session connects, the run waits for the
user's logon event (22 or 25), read as the administrator, and 10 s more.
After a sign-out it waits 15 s, then makes one short call. And each step
starts with one. With `--gateway-ssh` to the same machine, the time,
the logons and `quser` are read as the administrator
([findings](../../docs/findings/rdp.md#an-ssh-logon-during-an-rdp-logon-of-the-same-user-can-hang)).
A new session starts at least 5 s after the last one ended, and the
switch step starts after a sign-out, so its drive comes with a fresh
logon.
`test_live_all.py` tests these parts offline, and `run.sh` runs it. The run
takes about 30 minutes, and `--big` adds a file over 4 GB to the copy.

| Id | Check |
|---|---|
| V0 | where RdpProbe runs: the session type, a display, the pasteboard |
| V1, V2 | one session, the logons at the server, and a clean end (disconnected on the server, then signed out) |
| V3 to V8 | text, HTML and an image, both ways |
| V9 to V13 | files both ways, byte for byte; a cancel on the Mac; a dropped link during a copy; nothing left behind |
| V14 | text through the Mac's own pasteboard, when it is reachable |
| V15 to V18 | the redirection switch, with a file open and a copy running on `\\tsclient\Leyline`; no redirected devices |
| V19 | each codec and the hardware option: frames per second while a window animates, scrolls and moves; CPU, memory; a resize |
| V20, V21 | Polish keys with the Polish (Programmers) layout; the person's key stops the agent's text |
| V22 to V24 | reconnection after a drop; a refused login on reconnection (one 4625, no second attempt); with `--outage pf`, a silent outage of 30 s |
| V25, V26 | the helper crashes during a file copy and during H.264 decoding |
| V27 | nothing left in `$TMPDIR` |

### How it acts on each side

- **The Mac:** one `RdpProbe --live --machine` per session. Commands go to
  its standard input, and it prints each helper event (`EVENT`) and its own
  results (`APP`) as JSON lines. The commands of the person's live run work
  there too, with `drop`, `crash`, `end`, `wrong-password`, `local` and
  `got` added. Files from the server go to the run's own folder.
- **The server:** PowerShell over OpenSSH, as the test user. The SSH logon
  is not the RDP session: its clipboard and desktop are not the session's.
  So whatever needs the session runs as a scheduled task of the same user
  with the interactive logon type. Windows runs such a task only while the
  user is logged on, in the user's interactive session, which is the RDP
  session. The task writes its result as JSON, which the run reads over
  SSH. Scripts travel in Base64, because PowerShell 5.1 reads standard
  input in the console's code page.
- **Tasks:** the run registers, starts and deletes them through the Task
  Scheduler's COM API (`Schedule.Service`), not the ScheduledTasks
  cmdlets. Those use CIM, and on Windows Server 2025 CIM answers a
  standard user over SSH with "Access denied", the
  `root/Microsoft/Windows/TaskScheduler` namespace included: in the first
  run on 2026-12-08 `New-ScheduledTaskAction` raised
  `CimJob_BrokenCimSession` and every step in the session failed. The
  same user may use `schtasks.exe` and the COM API. The run does not use
  `schtasks /tr`: it holds at most 261 characters, too few for the
  task's arguments. A task has the interactive-token logon type, the
  limited run level, a 20-minute limit and no trigger. The run starts it
  at once and deletes it after reading its result.
- **What a task can see:** a task's process starts in the background, so
  Windows does not give its window the foreground. The run's click on the
  window does. The input check selects the Polish (Programmers) input
  language in its own window, and records it, the clicks and keys that
  reached the window, and whether it had the foreground. HTML goes to and
  comes from the clipboard as raw CF_HTML bytes: Windows PowerShell 5.1
  writes "HTML Format" in the ANSI code page
  ([findings](../../docs/findings/rdp.md#windows-powershell-51-writes-html-to-the-clipboard-in-ansi)).
- **The clipboard's start:** the run offers the Mac's clipboard only after
  the helper's `clip_ready`, which follows the server's Monitor Ready
  ([findings](../../docs/findings/rdp.md#a-clipboard-offer-before-monitor-ready-is-lost)).
- **Logons:** the Security log events 4624 and 4625 of the test user since
  each check began. The run counts as RDP sign-ins the network logons of
  `NtLmSsp` (NLA) and the logon types 10 and 7. Its own SSH logons are not
  counted.

### Preparing the lab server

Once, as an administrator, on the Windows 11 lab server:

1. OpenSSH Server:
   `Get-WindowsCapability -Online -Name OpenSSH.Server* | Add-WindowsCapability -Online`,
   then `Set-Service sshd -StartupType Automatic` and `Start-Service sshd`.
   The capability adds the firewall rule `OpenSSH-Server-In-TCP` (port 22).
   Limit it to the Mac:
   `Set-NetFirewallRule -Name OpenSSH-Server-In-TCP -RemoteAddress <Mac>`.
2. A key for the test account: its public key in
   `.ssh\authorized_keys` in the account's profile folder, owned by it,
   with no write access for other accounts. For an administrator, sshd reads
   `administrators_authorized_keys` instead, but the test account is not one.
   On the Mac, a `Host` entry in `~/.ssh/config` with that key, so that
   `ssh -o BatchMode=yes <target> whoami` works without a prompt.
3. The Security log: add the test account to the local group "Event Log
   Readers": `Add-LocalGroupMember -Group 'Event Log Readers' -Member <user>`.
4. The keyboard: the Polish (Programmers) layout for the test account
   (Settings, Time & language, Language & region), for V20.
5. As before: the account is in "Remote Desktop Users", and RDP requires
   NLA.

A standard user may register, through the COM API, a task that runs as
itself only while it is logged on, and nothing needs enabling unless a policy
forbids it. Remove the
key, the account and the firewall rule after the tests. The run removes
its tasks and its folder (`%LOCALAPPDATA%\LeylineP6`) at the end.

Not yet seen on the lab, because this slice had no access to it: that the
task starts in the RDP session, that "Event Log Readers" may read the
Security log, and how `Set-Clipboard -Path` files reach the client. The
first run shows each. V3, V1 and V10 fail with the reason if one does not
hold.

### Dropping the link

- `--outage shutdown` (the default, no root): the app shuts down its copy
  of the session's socket. The helper sees the connection end, and the
  server sees the client's side close without a disconnect message. A
  silent outage, where packets are lost, needs pf.
- `--outage pf`: a silent outage of 30 s. The run asks pf to drop every
  packet to and from the server's RDP port, in the anchor
  `com.apple/250.LeylineP6`, then flushes it and releases its pf token.
  macOS's default `/etc/pf.conf` evaluates `com.apple/*`. This needs root:
  `sudo pfctl` asks for the password in the terminal. The narrowest
  standing rule is a sudoers entry for `/sbin/pfctl` only.

### Without a GUI login

Checked on 2026-12-08, macOS 27.2.1 (26B131), on a Mac with no display
attached, from an account logged in over SSH only (`launchctl managername`
prints `Background`): RdpProbe creates its windows, receives the helper's
IOSurfaces, shows frames in its layers, and every automated test runs,
the H.264 ones through VideoToolbox included. S7 then has no control: the
pasteboard service does not exist in that session (1102), so it is INFO. The
Mac's pasteboard does not work there: `pbcopy` exits with 1 and
`NSPasteboard.setString` returns false. So the unattended run uses the
app's clipboard in memory (`--clipboard-store memory`), filled through
`local`. It also checks the real pasteboard (V14) only when one is
reachable: log in to the GUI as that user, in person or through Screen
Sharing, and keep the session open.

## Decisions made in the third slice

- Reconnection follows the rule of 2026-12-08, and `--arc` and `--arc-password`
  are gone.
- The app holds the password for the session and passes it only after the
  identity matched again, and the helper checks the same.
- A removed drive gets a stand-in in rdpdr's device manager instead of a
  FreeRDP change.
- The drive comes with the static rdpsnd channel and its fake backend
  (2026-12-09).
- `FREERDP_PREFIX` is fixed at build time and names the sandbox's library
  folder.
- The unattended run drives RdpProbe through standard input and output, and
  the server through OpenSSH and scheduled tasks.
