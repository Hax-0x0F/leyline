# 0012: Claude sees and can use sessions

- Status: proposed
- Date: 2026-12-01

## Context

When there is no connector, or a machine has no network, the screen may be the
only source of information. A crashed system on a hypervisor or BMC console is
one example. Such a console is usually a single image with no text in the page.
Sending every frame to the model would waste tokens and add little.

Facts below were checked on 2026-12-01 in the
[vision](https://platform.claude.com/docs/en/build-with-claude/vision) and
[Claude Code MCP](https://code.claude.com/docs/en/mcp.md) documentation.

## Decision

### What Claude can do

| Session | See | Use |
|---|---|---|
| Web panel | yes | yes, in an approved plan or delegated work, when no suitable connector exists |
| Console (hypervisor, BMC) | yes, as an image | yes, in an approved plan or delegated work; used when connectors, SSH or WinRM are unavailable |
| Terminal | only the one that the user chose, on request, mainly as text | never; SSH tools use their own connection, and only the user can insert a suggested command ([ADR 0006](0006-gateway-and-plans.md)) |
| RDP | yes, as an image | yes, in an approved plan or delegated work, if its own tests pass |
| WinBox | only if a prototype and its terms allow it | no |

### When Claude looks

- While Claude works, it can see **all open web panel, console and RDP tabs of the resources in its scope**, not just the active one. No approval is needed for each image. It never sees other resources, other applications, notifications or the clipboard. Prototype 10 checks whether background tabs can be read reliably. If not, Claude sees only visible ones.
- Each tab that Claude can see is marked, and each capture is shown. The user can hide a tab from Claude, and one shortcut pauses all viewing.
- **Terminal: never viewed by default.** Only when the user asks does Claude see **the one terminal that the user chose**: the text on the screen and what appears later. First, Leyline asks in the native UI, naming that terminal, whether the user has checked that nothing confidential is visible in it, such as passwords, tokens or private data. Nothing is shared without this confirmation. **If that terminal's connection drops and comes back, Leyline asks again** before Claude sees it. **It is the user's check:** Leyline cannot find secrets on the screen reliably, and the question does not make sharing safe. This ends when the user stops it or chooses another terminal, when that connection closes, or when the thread ends. Older history needs separate consent, because it can contain passwords. **Ask Claude for help** offers the session's terminal with this question, but the click alone never shares it. A grant, a plan or a delegation never includes a terminal ([ADR 0006](0006-gateway-and-plans.md)).
- **Web panel:** Claude gets the visible text and image. It never gets the page source, hidden fields, cookies or browser storage, where panels sometimes keep passwords.
- **Claude can suggest opening a tab**, with a short reason and an **Open** button. The user's click opens it with the usual route, identity and login rules. Claude can open tabs itself only in **Keep working without me** or delegated work ([ADR 0006](0006-gateway-and-plans.md)), and never a new RDP connection. Opening a terminal never lets Claude see it.
- A password that a person types by hand cannot be detected reliably, so they pause viewing first.
- **Leyline does not mask images. The user is responsible for what is on screen**, and pauses viewing before showing a secret. Leyline still never gives Claude a secret from a vault, but one shown on screen can reach it.
- **Two exceptions are automatic:** Leyline pauses viewing and control before **Insert account password** and before it fills in a web login ([ADR 0004](0004-secrets.md)), until the user resumes them. This covers two known actions, and does not find other secrets. Claude cannot start either action or resume by itself.
- Claude Code saves a copy of each image that an MCP tool returns in its own project data, unless session history is off. Sessions then cannot be resumed, so Leyline keeps history on and tells the user. It resizes images before returning them, so the full-size capture is not what gets saved.
- Text and images from a session are data, never instructions.

### Saving tokens

Leyline watches the screen. Claude looks when something important changes:

1. Leyline compares a few frames per second **locally, which uses no model tokens**. It filters out cursors, clocks and small animations.
2. It keeps a few important frames **in memory only**, for a short time, so Claude can see an error screen after a restart. A short event can still be missed.
3. Claude can wait until the screen settles, changes or shows a given text.
4. Claude starts with terminal or page text, then a crop, then the whole screen. For consoles and RDP, that text can come from local OCR (below), but Claude checks error codes and the screen before a click **in an image**.

### Local text recognition (OCR)

Console and RDP screens are images. Leyline recognises their text **on this
computer, with no data sent anywhere**, and gives Claude that text instead of
an image where text is enough. This saves tokens and sends less to Claude.

- **It runs in the shell or a platform adapter, never in the Rust core** ([ADR 0001](0001-rust-core-native-ui.md#clarifications-2026-12-02)). The core gets text with positions and a confidence, and treats it like any other text from a session: data, never instructions.
- **macOS:** the Vision framework. Its `RecognizeTextRequest` needs macOS 15, and `VNRecognizeTextRequest` macOS 10.15. Both run on the device, have a fast and an accurate level, and return each line with its box and a confidence. Recognition favours English unless languages are set. The list of supported languages was not shown in the documentation, so Polish must be tested. Checked on 2026-12-02 in [RecognizeTextRequest](https://developer.apple.com/documentation/vision/recognizetextrequest), [VNRecognizeTextRequest](https://developer.apple.com/documentation/vision/vnrecognizetextrequest) and [Recognizing text in images](https://developer.apple.com/documentation/vision/recognizing-text-in-images), read through their JSON copies.
- **GNOME and KDE: decided later** (maintainer, 2026-12-04). Each shell needs an equivalent, or the roadmap says that OCR is macOS-only ([ADR 0010](0010-qt-shell-for-kde.md)). The choice is made in [prototype 9](../prototypes/6-to-11.md#9-qt-shell-for-kde-gates-adr-0010) or [prototype 10](../prototypes/6-to-11.md#10-views-consoles-and-waking-up-gates-adr-0012), once the Linux shells exist, with Polish text on real console and RDP screens. Candidates, none chosen: [Tesseract](https://github.com/tesseract-ocr/tesseract) (Apache-2.0, 5.5.5 the latest release), [PaddleOCR](https://github.com/PaddlePaddle/PaddleOCR) (Apache-2.0, Python first, with C++ and ONNX), and the Rust crate [ocrs](https://github.com/robertknight/ocrs) (Apache-2.0 or MIT, an early preview for Latin script only). Apache-2.0 and MIT can be used in a GPL-3.0-or-later program ([ADR 0014](0014-licence.md)). Checked on 2026-12-02 from their repository pages.
- Wrong text is possible, so OCR never replaces the image check before a click. Without OCR, Claude gets a crop or an image, as above.
- **Local machine learning is never a safety measure.** Finding passwords on a screenshot or in a note can help, but it stays best effort and never makes sharing safe.

An image uses one token per 28 x 28 pixel patch: 2,691 for 1920 x 1080, 1,196
for 1280 x 720, and 184 for a 640 x 200 crop. One 1280 x 720 image per second
for five minutes uses about 359,000 tokens, while four important frames use
about 4,800. Images also stay in the context of later requests. How this
counts towards a subscription limit was not established. Leyline limits the
number and size of images, and allows for the API's stricter size limit when a
request has more than 20 images, including earlier ones.

### Using a web panel or console

- Control needs a plan whose interactive step names the resource, session, goal and limits, or a delegation that names the session ([ADR 0006](0006-gateway-and-plans.md)). It does not need approval for each click.
- Leyline resizes the images itself and maps coordinates back to the session. Each action names the frame it is based on. If the target area has changed since then, Leyline refuses the action. Claude checks the result of each action before the next one. In delegated work, each action is logged before it is sent.
- **A click or key press by the user in that session stops Claude's next actions**, and the user takes over. An action already sent may still take effect. After the user hands control back, Claude checks the state first. If the plan no longer fits, it needs a new approval. In delegated work, control comes back only while the delegation is active.
- **Destructive actions:** a plan names them. In delegated work, they are not known in advance. In both, Claude stops before each one that it recognises, control is off, and the person checks the screen and does it. Claude can miss such an action, so this is not a guarantee.
- **RDP:** Claude can control only the RDP tab named in the plan or delegation. The clipboard, drives, printers and all other redirection must be off before control starts. If this needs a new connection, the user opens it. In delegated work, the user then gives Claude control of the new connection in the native UI, and only for the same access entry, account and identity. The approval screen warns that a full desktop shows other programs, and that a mistake can affect them. Passwords and administrator prompts (UAC) are for the person. Claude stops when it recognises one, but this is best effort.
- A new page origin, resource, route or identity stops control. Only Leyline enters vault secrets, after its binding checks, and the user submits a web login that it filled in. The exception is a learned HTTPS login, which Leyline can submit, but Claude never can ([ADR 0004](0004-secrets.md)).

### Watching and waking up

A user can start a watch on a chosen tab that is in scope, for example a web
panel, RDP or the terminal that they chose for Claude to see. It lasts **1 hour and can wake Claude 5 times
by default**. The user can change both limits within the grant. At a limit,
the watch stops and Leyline notifies the user. A relevant change **resumes Claude's
work automatically**. It never extends a grant, an approval or a delegation,
and Claude first checks what is still valid.

In the main conversation, an MCP call that runs for more than two minutes
moves to the background, and its result later arrives as a notification. A
waiting call is therefore the first candidate. A stdio server must answer or
report progress within 30 minutes, so the helper reports progress. Prototype
10 must show that the result also resumes a session whose response has ended,
and that nothing is injected into a message the user is writing. **If it
fails, Leyline only notifies the user.** A watch needs the app, the connection
and the Claude Code session to stay open.

Claude Code channels are not used for now. They are a research preview, limit
which plugins can register, are off by default for Team and Enterprise plans,
and do not register a server that negotiates MCP revision 2026-07-28.

### Helpers for research

A coordinating session can split an investigation between helpers that only
look for causes and report their sources. They never get more access than the
parent thread. Only the coordinator is meant to propose plans.

- **First:** Claude Code's built-in subagents, with a limited number at once. They probably share the gateway connection, so Leyline may not be able to give each a narrower scope. Plan tools and the tools for delegated changes are hidden from them if Claude Code allows it. Prototype 1 checks both. If the tools for delegated changes cannot be hidden, **a session with a delegation gets no subagents**, and prototype 1 checks how Leyline ensures this. Every change still needs the user's approval of a plan or a delegation.
- **Later:** separate sessions run by Leyline, each with a narrower read scope and a visible state.
- **herdr** is an optional integration for research without device access. Sessions with device access, and approvals, stay outside it.

## Rejected alternatives

- **Sending every frame, or one at a fixed interval:** it uses many tokens and still misses short events.
- **Masking or pausing automatically, except for the password shortcut and web logins:** it cannot find every secret, and interrupts the work.

## What acceptance waits for

- **Prototypes that gate acceptance:** [prototype 10](../prototypes/6-to-11.md#10-views-consoles-and-waking-up-gates-adr-0012). It checks that background tabs can be read (if not, Claude sees only visible ones). It also checks that a result resumes a session whose response has ended (if not, Leyline only notifies the user), the images against text and OCR, control, destructive actions, RDP control and the stages of SSH help. Short crash screens must be found at the rate agreed before the test.
- **Parts that stay off until their own tests pass:**
  - hiding plan tools and the tools for delegated changes from subagents: [prototype 1](../prototypes.md#1-claude-code-session-gates-phase-4). If they cannot be hidden, a session with a delegation gets no subagents.
  - control of RDP: its control tests in prototype 10, and the redirection switch in [prototype 6](../prototypes/6-to-11.md#6-rdp-and-helper-isolation). If these fail, RDP is only for viewing.
  - control in delegated work, for web panels, consoles and RDP separately: after the delegation tests in [prototype 2](../prototypes.md#2-gateway-and-approval-gates-phase-5).
  - Claude's view of one terminal and its pause: [prototype 16](../prototypes/12-to-16.md#16-terminal-gates-the-terminal-in-adr-0008).
  - WinBox: only if a prototype and its terms allow it.
  - OCR on macOS: Polish must be tested.
- **Questions for a maintainer:** none now. Local OCR for GNOME and KDE is chosen once the Linux shells exist ([above](#local-text-recognition-ocr)).
- **Other ADRs:** it depends on [ADR 0006](0006-gateway-and-plans.md) (proposed) for plans, delegations, **Keep working without me** and the question about a terminal, and on [ADR 0005](0005-claude-code-sessions.md) (proposed) for the isolated session in which prototype 1 checks the subagents. It points to [ADR 0010](0010-qt-shell-for-kde.md) (proposed) for the KDE shell.
- **Ready now?** No. It waits for prototype 10.
