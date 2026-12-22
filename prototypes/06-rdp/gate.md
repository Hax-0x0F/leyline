# Prototype 6 on macOS: the gate (draft)

A draft for the user's decision on [ADR 0008](../../docs/adr/0008-sessions-and-routes.md),
written on 2026-12-09. It goes through the pass criteria of
[prototype 6](../../docs/prototypes/6-to-11.md#6-rdp-and-helper-isolation)
one by one. The evidence is the last automated run and the live checks in
[results.md](results.md): ids such as K7 are synthetic tests against the
kit's own server, ids such as V9 or G1 are live checks against the lab.

The lab is one Windows Server 2025 VM on KVM, which is the RDP server and
RD Gateway at once, with a standard test account. The Mac is macOS 27.2.1,
and the full run had no GUI login. The helper used FreeRDP 3.34.0 from Homebrew. The app's
own build, FreeRDP 3.34.1, passed the automated tests
([fourth-slice.md](fourth-slice.md#freerdp_prefix-with-the-apps-freerdp)).
Only the macOS shell is in this phase.

Verdicts: met, not met, not tested, or lab limit (the lab cannot show
it).

## Login and connection

| Criterion | Evidence | Verdict | Why |
|---|---|---|---|
| NLA with NTLM | L3, L4; V1 | met | one sign-in at Windows, two 4624 events (NLA's network logon and the interactive one) |
| The certificate checked against the confirmed identity | L1, L2, L2b; G2 | met | a mismatch reads no password and reaches no login |
| RD Gateway over HTTP, WebSocket and RPC | W1 to W12; G1-http, G1-websocket, G1-rpc | met | RPC only live: the stub gateway has no RPC |
| A wrong password | L5, L5b; G3, V23 | met | one 4625 and no second attempt |
| A locked account | unit test of the error mapping | not tested | FreeRDP's server cannot lock an account, and the lab run did not lock one |
| One login, never a retry with the password | L6, A4, W6, W11; V23, G3, G5 | met | each refusal stopped the attempts at once |
| Kerberos | none | not tested | later in the roadmap; both FreeRDP builds have no Kerberos |

## Clipboard (requirement 1)

| Criterion | Evidence | Verdict | Why |
|---|---|---|---|
| Text with Polish and other non-ASCII characters, both ways | K1, K4; V3, V6 | met | byte for byte |
| HTML, both ways | K2, K5; V4, V7 | met | the server's CF_HTML is UTF-8 |
| An image, both ways | K3, K6; V5, V8 | met | |
| One file, folders, 1,000 small files, non-ASCII names, both ways | K7, K8; V9, V10 | met | 1,003 of 1,003 files equal both ways |
| One file over 4 GB | descriptor unit test | not tested | the live run has `--big`, which was not used |
| Cancel a copy; drop the connection during one | K9 to K11; V11, V12 | met | no partial file left |
| Nothing left in temporary or FUSE folders | V13, V27; S0 | met | no FUSE: files pass as descriptors |
| The Mac's own pasteboard | S7; V14 | lab limit | the Mac had no GUI login, so no pasteboard; the app's clipboard in memory stood in |

## Picture (requirement 2)

| Criterion | Evidence | Verdict | Why |
|---|---|---|---|
| AVC444, AVC420, progressive, RemoteFX and no GFX | G-*; V19 | met | every codec decoded and drew |
| Scroll, drag a window, play a video: frames per second, input to picture, CPU and memory | G-*, I1; V19 | met at 1280 x 720 | about 30 frames per second when scrolling with GFX, 18 without |
| Video at 1920 x 1080 and on a HiDPI display | D-* | not tested | the live sessions used 1024 x 768 and 1280 x 720, and the Mac had no display |
| Hardware decoding on and off | G7; V19 "hardware option off" | not met | FreeRDP's VideoToolbox path ignores the setting; Apple chooses ([finding](../../docs/findings/rdp.md#the-hardware-option-does-not-reach-videotoolbox)) |
| Dynamic resolution without a new connection | D-avc420, D-progressive; V19 | met | a resize reached the server through the display channel |

The lab sets two limits on these numbers. The server has no GPU, so H.264
comes from Windows' software encoder, and video stayed near 11 to 27
frames per second. The KVM host also ran other work, so the numbers are
one run each and not a benchmark.

## Bad links (requirement 3)

The profiles ran through RD Gateway over HTTP at 1280 x 720, shaped on the
KVM host ([fourth-slice.md](fourth-slice.md#link-profiles)). The criteria
apply to the default settings on None and Poor, and to the minimum
settings on Bad and Minimum.

| Profile | Evidence | Verdict | Why |
|---|---|---|---|
| None | none recorded | not tested | the run of 00:56 was stopped; its default session hit the display stack failure below |
| Poor | none | not tested | that run's wait missed the Poor window; fixed in the run since |
| Bad, minimum settings | L-bad-minimum | met | key to echo 459 ms median and 538 ms at the 95th percentile, 21 frames per second scrolling, text readable within 0.5 s, 5 of 5 clicks and 10 of 10 keys |
| Bad, default settings | L-bad-default | for information | 6.5 frames per second scrolling; no criterion |
| Minimum, minimum settings | L-minimum-minimum | not met, rerun pending | no session: FreeRDP's 9 s activation timeout ran out; the helper now waits 60 s |
| Minimum, default settings | L-minimum-default | for information | key to echo 1.1 s median and 3.0 s at the 95th percentile, 1.2 frames per second, no input lost |
| Outage | L-outage | not tested | the run's wait gave up before the outage; fixed since |
| Settings that change only with a new connection | P5; fourth-slice.md | met | colour depth, connection type, performance flags, GFX codecs, redirection and keyboard layout |

The rerun of Minimum and the outage moves to a session with the user.

## Redirection off before Claude's control (requirement 4)

| Criterion | Evidence | Verdict | Why |
|---|---|---|---|
| A copy both ways with the clipboard and a drive on | R1; V15 | met | since the helper joins rdpsnd with the drive (below) |
| After the switch, the server's clipboard is empty and it cannot paste | R3; V16, V17 | met | |
| The local clipboard gets nothing from the server | R4; V17 | met | |
| The drive disappears; an open file and a running copy stop | R5, R6, R9; V16 | met | Windows reported a network error on both |
| A server request for the removed drive does not end the session | R9; V17 | met in the kit, lab limit live | in the live run no request reached the stand-in |
| Printers, smart cards, ports, USB and audio input are never opened | R7; V18 | met | rdpsnd plays nothing: its fake backend has no audio device |
| Only a person turns redirection back on, after control ends | R8, R10 | met | the switch is one way; a new connection is the way back |
| The switch works without reconnecting | R2; V16 | met | |

## Frames and input for Claude

| Criterion | Evidence | Verdict | Why |
|---|---|---|---|
| Frames while visible, covered, hidden and minimised | F1 | met in the kit | not repeated live |
| The person's input wins over the agent's | I3; V21 | met | |
| Polish keys through scan codes | I2; V20 | met | with the Polish (Programmers) layout in the receiving window |

## Helper

| Criterion | Evidence | Verdict | Why |
|---|---|---|---|
| A crash during a file copy | C3; V25 | met | the app survives, no partial file |
| A crash during H.264 decoding | C4; V26 | met | |
| A crash while Claude controls the tab | none | not tested | the control tests belong to prototype 10 |
| Nothing outside the helper's scope is reachable | S1 to S17 | met | the helper has no network, home folder, Keychain, pasteboard or window server |
| Reconnection as decided on 2026-12-08 | A1 to A6, W10 to W12; V22, V23, G4, G5 | met | at most 5 attempts, only to a matching identity |

## What the lab could not show

- No GPU on the server: H.264 came from Windows' software encoder.
- Host load: one run per measurement, on a KVM host that ran other work.
- No GUI login on the Mac in the full run: the real pasteboard (V14) was not checked. The profile run had one, so V14 can run next time.
- V17 live: no request reached the removed drive's stand-in.
- The hardware decoding switch: FreeRDP 3.34 does not pass it to VideoToolbox.
- Kerberos and a locked account: neither was tried.
- Linux shells: not in this phase.

## Open risks for the app

- `sandbox_init`: Apple marks it "No longer supported". [ADR 0026](../../docs/adr/0026-rdp-helper-confinement.md#decision) keeps it, with option C (a sandboxed executable) as the tested fallback, and names the events that trigger the switch.
- R10: after the switch a reconnection must not bring the drive back. The helper removes the drive from FreeRDP's settings, which R10 checks in the kit only.
- rdpsnd with the drive: Windows starts drive redirection only for a client that joined rdpsnd ([finding](../../docs/findings/rdp.md#windows-starts-drive-redirection-only-with-rdpsnd)). The helper now does so with FreeRDP's fake backend, which plays nothing. A later FreeRDP must keep that backend.
- The stand-in for a removed drive writes into rdpdr's device list, whose layout FreeRDP does not document. A FreeRDP update can break it, and R9 would then fail.
- A display stack failure ended one fresh session with the default settings through the gateway ([finding](../../docs/findings/rdp.md#windows-ended-a-fresh-session-with-a-display-stack-failure)). It was seen once.

## Recommendation on ADR 0008

Every requirement that prototype 6 names for the macOS shell is met or
waits only for lab runs. Clipboard, files and redirection (requirements 1
and 4) pass live. The picture (requirement 2) passes except the hardware
decoding switch, which FreeRDP does not offer on macOS. The Bad profile
passes, and Minimum and the outage wait for their rerun.

So the RDP part of ADR 0008, FreeRDP 3 in a helper with Leyline's own
binding, holds on macOS. The remaining gaps are lab runs (None, Poor,
Minimum, the outage, a 4 GB file, a locked account) and the Linux shells,
which come in their own phase.

Two ways forward, for the user to choose:

- Accept the RDP part now and track the open runs in issue #9. The
  macOS app can then take the helper into its bundle under ADR 0026.
- Wait for the link rerun with the user (Minimum and the outage), then
  accept. This costs one lab session and settles requirement 3.

The user allowed the coordinator to decide. On 2026-12-09 the coordinator chose the first way: the app takes the helper now, and the Minimum and outage reruns stay open in issue #9. The draft recommended the second, because requirement 3 is the one with a
failed row today. The ADR's status does not change in this draft.
