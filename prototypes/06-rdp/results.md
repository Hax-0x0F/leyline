# Results of prototype 6 on macOS

Run on 2026-12-04, macOS 27.2.1 (26B131), arm64, FreeRDP 3.34.0 from Homebrew, rustc 1.100.1 (20ddd0171 2026-11-25) (Homebrew), Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1).
Written by `run.sh --update`. The meaning of each result is in README.md.
The live run at the end is filled in by hand: copy it back after a new run.

FreeRDP build options that matter here: WITH_APPLE_VIDEOTOOLBOX=ON, WITH_FFMPEG=ON, WITH_FFMPEG_HWACCEL=OFF, WITH_GFX_H264=ON, WITH_OPENH264=OFF, WITH_KRB5=OFF, WITH_FUSE=OFF, WITH_CLIPRDR_FILE_APPLE=ON, WITH_CLIENT_SDL3=ON, WITH_CLIENT_MAC=OFF, WITH_OPENSSL=ON, WITH_PCSC=ON, WITH_SERVER=ON, WITH_VERBOSE_WINPR_ASSERT=ON.

3 INFO, 32 PASS.

| Id | Area | Test | Result | What happened |
|---|---|---|---|---|
| L1 | identity | First use prints both fingerprints and ends before any login | PASS | exit 10; certificate matches openssl's SHA-256, public key matches openssl's SPKI SHA-256; password bytes left unread in the pipe: 27 of 27; server: 1 connection, 0 logons |
| L2 | identity | A certificate that does not match the expected fingerprint is refused before the password is read | PASS | exit 11; outcome identity_mismatch, FreeRDP ERRCONNECT_TLS_CONNECT_FAILED; password bytes left unread: 27 of 27; server: 1 connection, 0 logons |
| L2b | identity | The window says why | PASS | Session ended: The server's certificate does not match the confirmed identity. Nothing was sent. |
| L3 | login | NLA with NTLM, the identity pinned by its certificate hash | PASS | certificate matched by certificate; connected: true; server: 1 connection, 1 logon |
| L8 | login | The password is not in the helper's arguments or environment | PASS | KERN_PROCARGS2 of the running helper (1204 bytes) contains the password: false; environment variables: ["HOME", "TMPDIR", "WLOG_LEVEL", "dyld_file", "executable_boothash", "executable_cdhash", "executable_file", "main_stack", "ptr_munge", "security_config", "th_port"] |
| P1 | picture | The helper's IOSurfaces reach the app through a Mach port and hold the server's picture | PASS | 2 surfaces of 1024x768, 4096 bytes per row, pixel format 42475241; surface 1 of the last frame: pixel (10,20) = RGB(2,6,96), (40,40) = RGB(240,240,240), (128,5) = RGB(64,64,64) |
| P2 | picture | Time to the first frame | INFO | from starting the helper to the first frame shown in the layer: 58 ms; in the helper: TCP handed over at 8.300000000000001 ms, connected at 19.7 ms, first frame copied at 20.4 ms (helper's clock from its start, sandbox included) |
| P3 | picture | Frames per second while the desktop is idle | INFO | 0.0 frames per second over 5 s (static synthetic desktop); 2 frames in all |
| C2 | crash | The helper is killed (SIGKILL) during a session: the app survives and shows that the session ended | PASS | helper: signal 9 (Killed: 9); app still running (pid 94843); window: "Session ended: the helper stopped (signal 9 (Killed: 9))."; last picture kept: true; frames shown before: 2 |
| L4 | login | NLA with NTLM, the identity pinned by its public key hash | PASS | certificate matched by public key; connected: true; server: 1 connection, 1 logon |
| L5 | login | A wrong password ends with a clear error and exactly one attempt | PASS | exit 12; outcome logon_failed (ERRCONNECT_LOGON_FAILURE): "The server rejected the user name or password."; server after 5 s: 1 connection, 0 logons; refused prompts and retries: [] |
| L5b | login | The window shows the error | PASS | Session ended: The server rejected the user name or password. |
| L6 | login | The server closes the connection after NLA: no second connection with the password | PASS | exit 13; outcome second_connection_refused (ERRCONNECT_SECURITY_NEGO_CONNECT_FAILED); FreeRDP asked for a second connection: true; server: 1 connection, 1 logon |
| L7 | login | The server drops a running session: no reconnection, the window says that the session ended | PASS | exit 0; outcome disconnected (ERRCONNECT_CONNECT_TRANSPORT_FAILED); a second connection asked for: false; server after 3 s: 1 connection; window: "Session ended: disconnected" |
| P4 | picture | Frames per second with a moving square (server at 60 updates per second, uncompressed surface bits) | INFO | 51.5 frames per second shown over 5.0 s |
| I1 | input | A click and Unicode text from the app reach the server through the helper | PASS | button events at the server: 2; Polish text of 6 characters, 4 of them outside ASCII, sent as Unicode key events: received unchanged: true |
| C1 | crash | The helper crashes (abort, SIGABRT) during a session with a moving picture: the app survives and shows that the session ended | PASS | helper: signal 6 (Abort trap: 6); app still running (pid 94843); window: "Session ended: the helper stopped (signal 6 (Abort trap: 6))."; last picture kept: true; frames shown before: 352 |
| S1 | sandbox | Cannot connect to another port on 127.0.0.1 | PASS | sandboxed: denied (Operation not permitted (os error 1)); without the sandbox: allowed (connected); connections the listener saw: 0 sandboxed, 1 without |
| S2 | sandbox | Can create an IOSurface | PASS | sandboxed: allowed (created); without the sandbox: allowed (created) |
| S3 | sandbox | Cannot list /Users | PASS | sandboxed: denied (Operation not permitted (os error 1)); without the sandbox: allowed (7 entries) |
| S4 | sandbox | Cannot list the synthetic home | PASS | sandboxed: denied (Operation not permitted (os error 1)); without the sandbox: allowed (2 entries) |
| S5 | sandbox | Cannot look up the DNS service (com.apple.dnssd.service) | PASS | sandboxed: denied (bootstrap_look_up: 1100); without the sandbox: allowed (found) |
| S6 | sandbox | Cannot look up the keychain server (com.apple.SecurityServer) | PASS | sandboxed: denied (bootstrap_look_up: 1100); without the sandbox: allowed (found) |
| S7 | sandbox | Cannot look up the pasteboard (com.apple.pasteboard.1) | PASS | sandboxed: denied (bootstrap_look_up: 1100); without the sandbox: allowed (found) |
| S8 | sandbox | Cannot look up the window server (com.apple.windowserver.active) | PASS | sandboxed: denied (bootstrap_look_up: 1100); without the sandbox: allowed (found) |
| S9 | sandbox | Cannot read /etc/hosts | PASS | sandboxed: denied (Operation not permitted (os error 1)); without the sandbox: allowed (read 230 bytes) |
| S10 | sandbox | Cannot read a file in another temporary folder | PASS | sandboxed: denied (Operation not permitted (os error 1)); without the sandbox: allowed (read 15 bytes) |
| S11 | sandbox | Can read back from its own folder | PASS | sandboxed: allowed (read 5 bytes); without the sandbox: allowed (read 5 bytes) |
| S12 | sandbox | Cannot read ~/.ssh/id_test (synthetic home) | PASS | sandboxed: denied (Operation not permitted (os error 1)); without the sandbox: allowed (read 30 bytes) |
| S13 | sandbox | Cannot read ~/Library/Preferences/test.plist (synthetic home) | PASS | sandboxed: denied (Operation not permitted (os error 1)); without the sandbox: allowed (read 9 bytes) |
| S14 | sandbox | Cannot run /bin/echo | PASS | sandboxed: denied (Operation not permitted (os error 1)); without the sandbox: allowed (exit Some(0)) |
| S15 | sandbox | Can use the inherited, connected socket | PASS | sandboxed: allowed (echo "ping"); without the sandbox: allowed (echo "ping") |
| S16 | sandbox | Can write into its own folder | PASS | sandboxed: allowed (written); without the sandbox: allowed (written) |
| S17 | sandbox | Cannot write into the synthetic home | PASS | sandboxed: denied (Operation not permitted (os error 1)); without the sandbox: allowed (written) |
| S0 | sandbox | FreeRDP writes nothing into the helpers' folders during sessions (no known_hosts, no certificate store) | PASS | no files |

## Live run

Run on 2026-12-04 by the coordinator, outside herdr, from the macOS host
above against a lab server: Windows 11 IoT Enterprise LTSC (build 26100),
default RDP listener with its self-signed certificate, a temporary
non-administrator account. The server's address and fingerprints are not
recorded here.

```sh
./run.sh live --host <host> --user <user>                        # first use
./run.sh live --host <host> --user <user> --fingerprint <sha256> # session
```

| Step | What happened |
|---|---|
| First use | exit 10, outcome `first_use`, FreeRDP `ERRCONNECT_TLS_CONNECT_FAILED`; no password asked for or sent. The certificate SHA-256 printed matched the SHA-256 of the certificate in the server's `Remote Desktop` store, computed on the server. Server: no 4624 or 4625 for the user. |
| Session | Pinned by the certificate hash, password on stdin. TCP handed to FreeRDP after 7.9 ms; the helper read the password after the identity matched; connected after 252.6 ms; picture 1024 x 768; first frame shown 358 ms after the helper started. One `logon_error_info` event (type `0xFFFFFFFE`, data 2) during logon. |
| Frames | 26.4 and 28.5 frames per second in the first two 5 s windows while the desktop drew the first sign-in, then 3.7, 0.6 and 0 on the idle desktop. |
| Server count | Security log for the user over the whole run: two 4624 (logon type 3, then type 10, from the client's address, 0.7 s apart), no 4625. One sign-in, no retry. |
| End | The app was stopped after 40 s; the session stayed disconnected on the server and was logged off by hand. Ending a session cleanly from the app is not part of this slice. |

Not checked live: wrong password, a changed certificate, gateway, clipboard,
GFX/H.264. The local tests above cover the first two.
