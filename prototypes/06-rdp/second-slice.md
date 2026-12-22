# Prototype 6 on macOS: the second slice

Part of the kit in [README.md](README.md): what the second slice found,
and the live checks that the coordinator runs. The last automated run is in
[results.md](results.md).

## The redirection switch

`redirect off` in the helper, once, in the running session:

- **Clipboard:** the helper sends an empty format list, so the server's
  clipboard owner has nothing to paste (R3). It refuses every later data
  and file request, answers and drops the server's format lists (R4), and
  stops a copy in progress (R6). FreeRDP cannot close a static channel in a
  session, so `cliprdr` stays open, and the helper's own code is the limit.
- **Drive:** the helper calls `RdpdrUnregisterDevice`, which sends
  `DEVICELIST_REMOVE` and frees FreeRDP's drive and its open files. It also
  releases the shared folder's Seatbelt extension, after which the kernel
  refuses the helper every new open under the folder (R5).
- **Requests for the removed drive (R9):** in FreeRDP 3.34.0 a server
  request for a device id that rdpdr no longer knows ends the whole
  session: `rdpdr_process_irp` fails with error 55 (`ERROR_DEV_NOT_EXIST`)
  and the channel error stops the connection. A running copy or a file
  open on the server makes such requests. Since the third slice the helper
  puts a stand-in under the removed id into rdpdr's device manager
  (`DEVMAN` and `DEVICE` are public in `<freerdp/channels/rdpdr.h>`). It
  answers every request with `STATUS_ACCESS_DENIED`, and a close with
  success. The helper reaches the device manager through its own add-in
  provider, which wraps the drive's `DeviceServiceEntry` and keeps its
  entry points. The session goes on, and a running copy fails on the
  server. The drive also leaves the settings' device list, so a
  reconnection does not announce it again (R10). FreeRDP itself is
  unchanged.
- **Never opened (R7):** the client joins only `cliprdr`, `rdpdr` and
  `drdynvc`, and since 2026-12-09 `rdpsnd` with its fake backend next to
  the drive ([third-slice.md](third-slice.md#the-drive-needs-rdpsnd-decision-of-2026-12-09)),
  announces one file system device, and refuses the dynamic
  channels for audio input, USB (`URBDRC`), cameras and touch input that
  the server tries. No printer, smart card, serial or parallel port is
  announced. The profile denies every Mach lookup except the three it
  names, so audio and PC/SC services are out of reach as well.
- The switch is one way (R8): the helper has no command to turn
  redirection on again. Only a new connection does, and the app decides who
  may open it.

## Findings of the second slice

- **VideoToolbox inside Seatbelt** needs `mach-lookup` of
  `com.apple.coremedia.videodecoder` and `com.apple.trustd.agent`. Without
  them `VTDecompressionSessionCreate` fails with -12906 and every H.264
  frame is dropped. Found by allowing groups of names in turn. Why trustd
  is needed is not established.
- **Hardware decoding cannot be switched off** through FreeRDP with
  VideoToolbox: `H264_CONTEXT_OPTION_HW_ACCEL`, which FreeRDP sets from
  `SoftwareGdi`, is ignored, and Apple's decoder selection decides
  (`libfreerdp/codec/h264.c` and `h264_videotoolbox.m`, tag 3.34.0). G7
  runs AVC420 with the option off and measures the same. The decoder logs
  "hardware" or "software" only at DEBUG, which did not show with the
  helper's log filter, so which one ran is not established.
- **ARC needs the password again with NLA.** FreeRDP keeps the server's
  cookie and sends it in the new connection's client info, but
  `freerdp_reconnect` runs the whole connection sequence, CredSSP included.
  The helper cleared the password after the first connection, so NLA asks
  `AuthenticateEx`, which refuses: no second password attempt, and no
  reconnection (A1). When the app passes the password again (A2), the
  session comes back with the cookie, and the server counts a second NLA
  logon. The app gives the helper the new socket over fd 5, so the helper
  still has no network: `TCPConnect` hands out one socket per connection
  attempt that the helper itself started.
- **Channel add-ins need a provider.** With `freerdp_new` instead of
  `freerdp_client_context_new`, the helper must call
  `freerdp_register_addin_provider` with
  `freerdp_channels_load_static_addin_entry`. Otherwise FreeRDP looks for
  channel plugins as files, and fails.
- **WLog below WARN writes to standard output**, which is the helper's
  event line. The app keeps such lines apart and runs the helper with
  `WLOG_LEVEL=WARN`. An empty `WLOG_FILTER` makes `freerdp_context_new`
  fail.
- **A drive registered too early is lost.** `RdpdrRegisterDevice` in the
  channel's connect event gave an id that rdpdr freed when it started, and
  the server's next request for it ended the session. The drive now goes
  into the settings' device list before the connection.
- **Seatbelt cannot be narrowed** in a running process: a second
  `sandbox_init` fails with "Operation not permitted". A Seatbelt extension
  (`sandbox_extension_issue_file` in the app, `sandbox_extension_consume`
  and `sandbox_extension_release` in the helper) can be revoked, and
  descriptors opened before stay valid. This API is undocumented, as
  `sandbox_init` is deprecated.
- The synthetic server's own pitfalls (opening `drdynvc` once only,
  starting `cliprdr` before licensing ends, AVC444 after a resize) are
  commented in `server/channels.c`.

## Live checks of the second slice

`./run.sh live-all` runs these checks without a person at the Mac or the
server: see [third-slice.md](third-slice.md#the-unattended-live-run). The
steps below are for a run by hand.

Add `--check` to the session command. During the session, commands typed
in the terminal drive the checks: `offer`, `paste text|html|dib|files`,
`cancel`, `off`, `resize W H [SCALE]`, `keys-pl`, `person-vs-agent`,
`stats` and `quit`. Files from the server go to `~/Downloads/leyline-p6`.
Run the PowerShell commands in the session, as the test user.

1. **Clipboard** (`--check clipboard`). Copy text with Polish letters, a
   part of a web page and an image on the Mac, type `offer`, paste each on
   the server (Notepad, WordPad, Paint), and compare with
   `Get-Clipboard -Format Text` and `Get-Clipboard -TextFormatType Html`.
   Copy the same on the server, type `paste text`, `paste html` and
   `paste dib`, and compare on the Mac. Files: copy a test tree on the Mac
   (one file, folders with subfolders, 1,000 small files, non-ASCII names,
   one file over 4 GB), `offer`, paste it in Explorer, and compare
   `Get-FileHash -Algorithm SHA256` with `shasum -a 256`. The other way:
   copy it in Explorer and `paste files`. Cancel each way once, and pull the
   network cable during one copy. Afterwards no `.part` file is left in
   `~/Downloads/leyline-p6`, and no `leyline-p6-live.*` folder in `$TMPDIR`.
2. **Switch** (`--check redirection --drive <folder>`). Before: copy both
   ways and open a file from `\\tsclient\Leyline`. Start a copy from the
   drive in Explorer, then type `off`. On the server, `Get-Clipboard`
   returns nothing, pasting gives nothing, `Test-Path \\tsclient\Leyline` is
   false, and the copy stops. The session must survive (R9, since the
   third slice). On the Mac, `paste text` must be refused.
   `Get-PnpDevice -PresentOnly` and the printers list show no redirected
   printer, smart card, serial port, USB device or microphone.
3. **Picture** (`--gfx avc444`, then `avc420`, `progressive`, `rfx` and
   `none`, and once more with `--check hardware-off`). Scroll a long page, drag
   a window, play a 1080p video. The program prints frames per second, and
   `stats` prints CPU and memory. Resize the window and type `resize W H`
   with the new size: the desktop follows without a new connection (one
   type 10 4624 for the run).
4. **Input** (`--keyboard-layout 0x415`). With the Polish (Programmers)
   layout on the server and Notepad focused, `keys-pl` types `A` and an
   `a` with an ogonek (U+0105).
   `person-vs-agent` types an agent's text and then a space as the person:
   the agent's text stops at the space.
5. **Reconnection** (on by default since the third slice). Type `drop`,
   or block the server's port in the Mac's firewall for 30 s: the session
   comes back on its own with the password the app holds. Count the 4624.
   Then type `wrong-password` and `drop`: one 4625, no second attempt, and
   the window asks to connect again.
6. **Crash.** During a file copy and during a video, `kill -ABRT` the
   helper's process: the window says that the session ended, and no `.part`
   file is left.

The Security log for the run:
`Get-WinEvent -FilterHashtable @{LogName='Security'; Id=4624,4625; StartTime=(Get-Date).AddHours(-1)}`,
filtered for the test user.
