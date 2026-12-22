# macOS: Web tab

Part of [Leyline for macOS](../README.md).

## Web tab

Version 1 opens a resource's `web` access entry in a tab with WKWebView. It
fills a login from a vault at the entry's own HTTPS origin, and the person
submits it ([below](#logins-from-vaults)). It is built as the SSH tab
was: provisional where [ADR 0008](../../../docs/adr/0008-sessions-and-routes.md)
is proposed, and no routes.

- **Opening** is the SSH tab's ([ADR 0020](../../../docs/adr/0020-main-window.md#opening-a-resource)):
  double-click, Return, the context menu, **Connect** in the resource's
  details, **Session › Open Access** (⌘↩) and Open Quickly. Opening an entry
  that has tabs goes to the one that was active last.
- **Two views of one device:** **Session › Open in New Tab** (⌥⌘↩) opens
  another tab of the selected web tab's entry, or of the selected resource's.
  Option with double-click or Return in the sidebar, the Option item in the
  context menu, and Option-Return in Open Quickly do the same. The tabs share
  the resource's store, so a sign-in, a confirmed certificate, an HTTP login
  and the plain HTTP consent are not asked again. A new tab opens in the
  tab group with focus. **Move Tab to New Group** (⌃⌘T) or a drag puts the
  two views side by side ([tab groups](../README.md#what-works)).
- **The target** comes from the core (`web_target`): scheme, host, port and
  path of the entry's URL. Shared data chooses nothing else. The core refuses
  a URL with a user name or password, a host that is not a plain name or
  address (an international name must use its `xn--` form), port 0, and a
  **loopback host** (`127.0.0.0/8`, `0.0.0.0/8`, `::1`, `::`, their IPv4-mapped
  forms, `localhost` and its subdomains, also written as numbers such as
  `127.1` or `2130706433`).
- **Store:** each resource has its own persistent `WKWebsiteDataStore`, by an
  identifier made from a digest of the workspace and the resource, apart from
  the default store and from every other resource, also when two resources
  have the same address. The space web store of [ADR 0021](../../../docs/adr/0021-google-sign-in-and-workspace.md)
  is **not built**: `WebStoreIdentity` is its seam, where a resource that a
  person confirmed locally for its space's store would get the space's
  identifier. Nothing clears a store yet (no Sign out of space).
- **Loopback** ([ADR 0008](../../../docs/adr/0008-sessions-and-routes.md#sessions),
  layer 2): every web tab gets a WebKit content rule
  (`WebLoopbackRule`) that blocks every load of the same loopback hosts, by
  any scheme and from the page, a frame, a script, an image, a form or a
  WebSocket. A tab that cannot compile the rule loads nothing. The page also
  cannot move the tab to a loopback address: the tab says that it was
  blocked.
- **Only the resource's origin:** the top-level page stays at the entry's
  origin, or the same host over HTTPS on port 443 when the entry is plain
  HTTP. Any other navigation is stopped and the tab says so. Frames may show
  other origins. A link that opens a new window opens in this tab when it is
  the resource's origin. Downloads are refused, with a message. The page's
  alerts, confirmations and prompts are sheets that name its origin, and
  uploading a chosen file works.
- **Certificates:** the system's trust comes first, so a certificate that the
  system trusts for the host is accepted, also after a renewal with a new key.
  One that it does not trust (a private CA or self-signed) needs the person to
  confirm the SHA-256 of its key (`sha256/…`, the form of `identity.tls_spki`),
  for this access entry, host and port only. **A changed key that the system
  does not trust is a hard stop with no override.** Expected keys in the
  workspace are compared on every connection, also for a certificate that
  the system trusts. A match never grants trust by itself. Every other host
  and port keeps the system's checks. The app has
  `NSAllowsArbitraryLoadsInWebContent` (prototype 4: without it WebKit
  refuses a certificate that the tab accepted, and plain HTTP), which
  applies to web views only. WebKit reuses an open connection, so a changed
  certificate is seen on the next connection (prototype 4, T2 and T5).
- **Plain HTTP** and emergency access: the tab shows a warning, and nothing
  loads until the person clicks **Open Anyway** (or **Open**). It asks again
  each time the entry opens, except in a new tab beside an open one where the
  person already agreed. The bar shows an open lock.
- **HTTP authentication** (Basic, Digest): a native sheet names the server's
  origin, shows its realm as the server's own text, and warns when the login
  is sent without encryption. The login goes to WebKit with persistence
  `.none`, so neither WebKit nor the system keeps it, and WebKit asks for
  every request (prototype 4, B7 and B8). `HTTPLoginMemory` answers those
  requests from memory, per protection space: a typed login for the open
  tabs of its access entry, never another entry of the resource, until the
  last of them closes, and a login from a vault only for the tab it was filled
  in (see below). The sheet says which of the two applies. Every lock and
  closing the workspace clear both, and a vault that locks after its idle
  time clears the vault ones. Only the resource's own origins get a
  login. A rejected login asks again. Client certificates, NTLM and Kerberos
  are refused.
- **The bar:** Back, Forward, Reload or Stop, a lock that says how the
  server's identity was checked, and the address, read-only and selectable.
  Around the address it is the session status line (ADR 0033, section 3): the
  state with the time connected before it, "Direct" and "Encrypted (HTTPS)" or
  "Not encrypted (HTTP)" after it. Over a tab that loaded nothing it says the
  state only.
  **Session** has Back (⌘[), Forward (⌘]) and Stop Loading (⌘.), and ⌘R is
  **Reload Page** in a web tab. The standard Edit menu makes ⌘V and the other
  editing keys work in pages (prototype 4's finding).
- **Local network:** macOS asks once whether Leyline may reach devices on the
  local network (`NSLocalNetworkUsageDescription`, in English and Polish).
  Until it is allowed, a panel cannot be reached. An ad hoc signature changes
  with each build, so a newly built Debug app can be asked again. A build
  signed with a local identity keeps its answer
  ([Signing](signing.md)).
- Strings are in their own catalogue,
  [Web.xcstrings](../Sources/Leyline/Resources/Web.xcstrings).

### Logins from vaults

The tab follows ADR 0004's [web logins](../../../docs/adr/0004-secrets.md#web-logins)
through the SSH tab's `Logins` path ([SSH tab](ssh-tab.md#logins-from-vaults)):
auto, the picker (**Log In As…**), manual entry, one confirmation of the
binding, emergency access (one screen that, on the first use, also shows the
binding) and one attempt. **Leyline fills, the person
submits:** nothing clicks, presses Enter or submits a form.

- **Identity first.** Before each fill the tab reads the trust of the
  connection that served the page, checks it as for loading (the system
  trusts it, or the person confirmed its key, and the workspace expects it
  when it lists keys), and reports the key with `tls_identity_confirmed`.
  The core then binds the origin: protocol, host, port and key. A changed
  key asks again.
- **Plain HTTP is never filled.** ADR 0004 allows a password there only
  after route and peer checks, which are not built, and the core refuses
  (`web-identity-not-confirmed`) and the person types the login.
- **Auto** fills only a clear login form in the top-level page at the bound
  origin, when the form and its buttons submit to that origin
  (`WebFillRules`). Fields are found by type, `autocomplete`
  (`username`, `current-password`, with `new-password` left out) and
  visibility. Several password fields, several forms, a hidden field or a
  field outside a form are unclear: the bar says to use **Fill Here**. A user
  name page and a password page are each checked and filled. Auto runs when
  a page loads or a script adds a form, and it never opens the picker by
  itself: the bar offers **Log In As…**.
- **Fill Here** (*Session › Fill Here* and the page's context menu, and the
  [glossary](../../../docs/glossary/data.md#fill-here) has its PL term) fills the field that the person clicked
  in: a user name field gets the user name, a password field the password.
  The same checks apply, and the field may be in a frame whose origin is
  exactly the page's and the bound one. A frame of any other origin is
  refused.
- **Once per connection.** A tab is one connection. After a password was
  filled, a login form that appears again is not filled: an empty password
  field after the fill records the attempt as unknown, which stops the
  entry, and the bar offers Log In As…. The core also opens the picker
  (`already-filled`) for auto on that connection, and `fill_web` refuses an
  attempt of auto made before the first fill (`AlreadyFilled`). Fill Here
  with auto's login is refused too, but a login the person chooses with Log In
  As… fills again, also through Fill Here when the form is unclear
  (ADR 0004: a person's own choice may fill again). A page without a password
  field after the fill records the login as accepted. Closing the tab first
  records it as unknown. The server's status alone never decides a form,
  because a rejected form often comes back with 200.
- **HTTP authentication** over HTTPS at the bound origin fills Leyline's own
  window from the vault, with the entry's user name. The person checks it
  and logs in. The server's answer without 401 records it as accepted. A
  rejection asks again with an empty window. The login
  answers that tab's later requests only: another tab, also of the same
  entry, goes through the core again, so emergency access is confirmed and
  the binding checked for each connection. After a lock the tab asks the
  person.
- **The password** reaches Swift only inside the core's `WebFillSink` call,
  as the string that the page script or the window field needs. It is not
  kept, logged or recorded. **Best effort:** Swift's copies, WebKit's, the
  page's and the field's are not cleared, and the page can read and send
  the value as soon as it is filled (prototype 4, W3 and W22).
- **The scripts** run in Leyline's own content world. They set the value and
  dispatch the `input` and `change` events, and check the origin, the form
  and the field again just before filling. After a fill, a submission by a
  button to another origin is blocked, but a page script that calls
  `form.submit()` is not (W20).
- **Claude's view** pauses before every fill (`ClaudeViewGate`). The tab has
  no Claude feature yet, so the pause is a seam that nothing reads.
- **Records:** each filled password starts a session record
  (`filled-password`, with the emergency mark), ended with the answer.
  Emergency access that worked shows the reminder to change the password.

### Provisional until ADR 0008 is accepted

Confirmed certificate keys are kept in
`~/Library/Application Support/<bundle id>/web/certificates`, one line per
key under a digest of the workspace, resource, access entry, host and port,
so the file holds no names or addresses (ADR 0004 puts local state in the
keychain, which is not built yet). An entry with a route other than `direct`,
or one whose route cannot be known, is refused before any connection. Website data is in
`~/Library/WebKit/<bundle id>/WebsiteDataStore/<store id>/`.

### Not tested yet

The fill steps of `ui-web.sh` (12 to 19) have not run: they were written
without a GUI session, the parts of steps 14, 17 and 19 for the M3
review's S1 and S2 on 2026-12-04. Neither have the tab group steps in its step 6
(added on 2026-12-04): they were written in a herdr pane, where the loop
tests do not run, and checked only by `swift test` and reading the code.
Not checked at all yet: dragging a tab with the mouse and the drop
highlight, the dividers and their minimum width, the accent colour moving
with focus, keyboard focus following the group, VoiceOver reading the
groups, light and dark appearance, Increase Contrast, and the PL menu
titles in a narrow menu. Also opening from Open Quickly with Option-Return
and from the sidebar with Option (the menu command is tested), the one emergency screen with its binding
in step 18 (issue #5, 2026-12-04), a certificate that the system trusts
(the lab has no CA that the system trusts), a private CA whose certificate
changes but keeps its key, Digest authentication, the page's alerts, uploads,
a real panel (RouterOS WebFig, a NAS), VoiceOver through a whole page, and
Intel Macs. The HTTP login sheet's sentence for a login from a vault
(issue #10, 2026-12-04) is checked by `swift test` only, and the loop's HTTP
login step has not run with it.
