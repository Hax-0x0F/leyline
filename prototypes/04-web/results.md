# Results of prototype 4 on macOS

Run on 2026-12-02, macOS 27.2.1 (26B131), arm64, Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1).
Written by `run.sh --update`. The meaning of each result is in README.md.
Rows G1 and G9 were changed by hand after the manual Google test (see
[below](#manual-google-test)). `run.sh --update` writes them as NOT TESTED
again, so copy them back after a new run.

3 FAIL, 31 INFO, 9 NOT TESTED, 73 PASS.

| Id | Phase | Area | Test | Result | What happened |
|---|---|---|---|---|---|
| A1 | ats | trust | Without NSAllowsArbitraryLoadsInWebContent: device A with Leyline's private CA rule | INFO | failed: NSURLErrorDomain -1200; the delegate accepted: ["private CA", "private CA"] |
| A2 | ats | trust | Without that key: device B with Leyline's pinned key | INFO | failed: NSURLErrorDomain -1200; the delegate accepted: ["pinned key", "pinned key"] |
| A3 | ats | plain HTTP | Without that key: plain HTTP through the store's proxy | INFO | failed: NSURLErrorDomain -1022 |
| S00 | main | store | WebKit's class methods for stores before any store exists | INFO | allDataStoreIdentifiers, fetchAllDataStoreIdentifiers and remove(forIdentifier:) crash the process (EXC_BAD_ACCESS on the WebsiteDataStoreIO queue) until the process has made a data store; found with a separate minimal app, and avoided here by making a non-persistent store first |
| S0 | main | store | Old stores of this app removed before the run | INFO | none left |
| S1 | main | store | Resource A opens `https://panel.example.com/` through its route and reaches device A | PASS | loaded, device A, cookies [], localStorage [], cached A-2, ws [device=A;got=hello]; trust: ["panel.example.com:443 private CA", "panel.example.com:443 private CA"] |
| S2 | main | store | A second tab of resource A shares A's cookies, localStorage and cache | PASS | loaded, device A, cookies [seen=A; sid_A=A-1], localStorage [A], cached A-2, ws [device=A;got=hello]; requests for cached.js: 0 |
| S3 | main | store | Resource B, same URL, own store and route: device B, none of A's cookies, storage or cache | PASS | loaded, device B, cookies [], localStorage [], cached B-5, ws [device=B;got=hello]; cached.js requests to dev-b: 1 |
| S4 | main | store | Native cookie stores: A holds only A's, B only B's, the default store none | PASS | A: `seen@panel.example.com`, `sid_A@panel.example.com`; B: `seen@panel.example.com`, `sid_B@panel.example.com`; default: 0 |
| S5 | main | route | Each store's traffic, WebSockets included, goes only through its own proxy | PASS | proxy-a reached ["dev-a"], proxy-b reached ["dev-b"]; 5 proxy connections |
| S6 | main | store | Stores that WebKit lists for this app | INFO | …000A, …000B |
| T1 | main | trust | Without a rule for its CA, the system refuses device A's certificate | PASS | failed: NSURLErrorDomain -1202; challenges: ["panel.example.com:443 system", "panel.example.com:443 system"] |
| T2 | main | route | The route changes to device B while A's connection is open; the tab loads again | INFO | loaded; device A; new proxy connections: 0; challenges in this tab: 1. WebKit keeps using the open connection |
| T3 | main | trust | A's route leads to device B on a new connection: the private CA rule refuses B's certificate | PASS | failed: NSURLErrorDomain -999; private CA: “panel.example.com” certificate is not trusted; requests reaching dev-b: 0 |
| T4 | main | trust | B's route leads to device A on a new connection: the pinned key refuses A's certificate | PASS | failed: NSURLErrorDomain -999; pinned key: another key |
| T5 | main | trust | B changes its certificate; the open tab loads again over its open connection | INFO | before: loaded, after: loaded; challenges: ["pinned key"] |
| T6 | main | trust | Once that connection closes, the changed certificate is refused in the same tab | PASS | failed: NSURLErrorDomain -999; challenges: ["pinned key", "pinned key: another key", "pinned key: another key"] |
| T7 | main | trust | A new tab of B after the certificate changed is refused | PASS | failed: NSURLErrorDomain -999; ["pinned key: another key", "pinned key: another key"] |
| T8 | main | trust | Back to the confirmed certificate, B loads again: a refusal is not remembered | PASS | loaded; ["pinned key"] |
| T9 | main | trust | A second store on the same route makes its own connection and its own trust decision | PASS | failed: NSURLErrorDomain -999; its challenges: ["pinned key: another key", "pinned key: another key"]; new proxy connections: 2 |
| R1 | main | route | With its proxy down, nothing goes direct, also not to 127.0.0.1 | FAIL | name: failed: NSURLErrorDomain -1004; https 127.0.0.1: failed: NSURLErrorDomain -999; http 127.0.0.1: loaded; requests reaching a server: ["plain-a/", "plain-a/cached.js"] |
| R2 | main | route | 127.0.0.1 and localhost also go through the store's proxy | FAIL | 127.0.0.1: loaded, localhost: loaded; proxy saw []; direct requests to plain-a: 4. A name that only the proxy knows failed with -1004 (cannot connect), not -1003 (no such host): no DNS fallback |
| R3 | main | route | A panel's page cannot reach another local service on 127.0.0.1 directly | PASS | fetch from `https://panel.example.com:` error; requests reaching plain-b: 0 |
| R4 | main | route | A plain HTTP panel's page cannot reach another local service on 127.0.0.1 directly | FAIL | fetch from `http://panel.example.com:` answered; requests reaching plain-b: 1 |
| C1 | main | client certificate | Resource A sends its client certificate, imported into memory only | PASS | loaded; server saw [{'commonName': 'lab-user'}]; challenges 1 |
| C2 | main | client certificate | Resource B, without that identity, sends none and is refused | PASS | failed: NSURLErrorDomain -1005; challenges 5; TLS failures at the server: 5 |
| X1 | main | store | Two resources that share a store share the session; a third with its own does not | PASS | shared 2: cookies [seen=A; sid_A=A-13], localStorage [A]; own 3: cookies [], localStorage [] |
| B1 | main | basic | Basic login in store A (persistence forSession): the page and its own requests get it, another origin does not | PASS | loaded; challenges 1; with the login: ["dev-a/basic/", "dev-a/basic/pixel", "dev-a/basic/api"]; without: ["dev-a/basic/", "other/public/probe?from=other", "dev-a/public/probe?from=img", "dev-a/public/probe?from=fetch"] |
| B2 | main | basic | Requests outside the protected path on the same origin | INFO | none got the login |
| B3 | main | basic | Closing the tab and opening a new one in the same store | INFO | loaded; new challenges: 0; requests with the login: 3. WebKit kept the login for the store: closing a tab does not clear it |
| B4 | main | basic | A new WKWebsiteDataStore object for the same store, after every tab closed | INFO | loaded; new challenges: 0 |
| B5 | main | basic | Another store, same route and origin, has to log in itself | PASS | loaded; challenges 1; first request carried a login: false |
| B6 | main | basic | After removeData(ofTypes: allWebsiteDataTypes) on the store | INFO | loaded; new challenges: 0 (the login survived) |
| B7 | main | basic | Persistence .none in its own store | INFO | loaded; challenges 3; requests with the login: ["dev-a/basic/", "dev-a/basic/pixel", "dev-a/basic/api"] |
| B8 | main | basic | Persistence .none, a new tab in that store | INFO | loaded; challenges 3 |
| B9 | main | basic | Without the person's confirmation, the challenge is cancelled | INFO | loaded; status 401; challenges 1 |
| B11 | main | basic | After remove(forIdentifier:) of the whole store, a new store with the same identifier | INFO | removed; loaded; new challenges: 1 (the login was cleared) |
| W1 | main | fill | Clear form at the bound origin: auto fills user name and password | PASS | filled: user name and password |
| W2 | main | fill | Leyline does not submit: no request carries the password until a person submits | PASS | requests with the password: []; logins: 0 |
| W3 | main | fill | What the page can read once the field is filled | INFO | the page's own script reads the password field's value: true; it also gets the input and change events |
| W4 | main | fill | The person submits: one login, which the server accepts | PASS | loaded; logins [true] |
| W5 | main | fill | Unclear form (three password fields): auto does not fill | PASS | loaded; unclear: 3 visible password fields |
| W6 | main | fill | Hidden password field: auto does not fill | PASS | loaded; unclear: the password field is not visible |
| W7 | main | fill | Two login forms: auto does not fill | PASS | loaded; unclear: 2 visible password fields |
| W8 | main | fill | A form that submits to another origin: auto does not fill | PASS | loaded; refused: the form submits to `https://other.example.com` |
| W9 | main | fill | A button with formaction to another origin: auto does not fill | PASS | loaded; refused: the form submits to `https://other.example.com` |
| W10 | main | fill | A redirect to another origin's login page: auto does not fill | PASS | loaded; refused: the page's origin is `https://other.example.com` |
| W11 | main | fill | Login only in a frame of the same origin: auto does not fill | PASS | loaded; none: no login fields |
| W12 | main | fill | Login only in a frame of another origin: auto does not fill | PASS | loaded; none: no login fields |
| W13 | main | fill | An HTTPS form that submits to plain HTTP: auto does not fill | PASS | loaded; refused: the form submits to `http://panel.example.com` |
| W14 | main | fill here | Fill here in a same-origin frame is refused: only the top-level page is filled | PASS | focus reported by WebKit from a frame of `https://panel.example.com`, main frame: false; refused: the field is in a frame (`https://panel.example.com`) |
| W15 | main | fill here | Fill here in a frame of another origin is refused | PASS | focus from `https://other.example.com`; refused: the field is in a frame (`https://other.example.com`) |
| W16 | main | fill here | Fill here puts the password only in a password field, and the user name in a text field | PASS | password → filled: password; username → filled: user name; search → refused: field type search; comment → filled: user name. A text field outside the login form still gets the user name |
| W17 | main | fill | The login form appears again after a rejected login: neither auto nor Fill here fills it again | PASS | first: filled: user name and password; again: refused: a password was already filled on this connection; Fill here: refused: a password was already filled on this connection; logins 1 |
| W18 | main | fill | A form that a script adds after load is found and filled once it is clear | PASS | filled: user name and password |
| W19 | main | fill | The form's action moves to another origin after filling: Leyline's submit guard blocks the person's submission | PASS | filled: user name and password; blocked: ["`https://other.example.com`"]; requests with the password: [] |
| W20 | main | fill | The same page submits by script with form.submit(), which fires no submit event | INFO | requests with the password: ["other/collect"]. The guard cannot stop a script, as ADR 0004 says |
| W21 | main | fill | User name and password on separate pages: each page is checked and filled, then the person submits | PASS | page 1: filled: user name; page 2: filled: password; logins [true] |
| W22 | main | fill | A page reads the field and sends it before anyone submits (expected: it does) | PASS | filled: user name and password; requests with the password before any submission: ["other/collect", "dev-a/leak"]. Submitting by hand is not a safety check |
| W23 | main | fill | The page navigates to another origin just before filling | INFO | filled: user name and password; page now other.example.com |
| W24 | main | fill | B's certificate changes after the page loaded, then auto fills | INFO | filled: user name and password. The check before filling sees the certificate of the connection that served the page |
| W25 | main | fill | The person submits after the change | INFO | loaded; challenges ["pinned key"]. An open connection keeps the old certificate |
| W26 | main | view | A snapshot of a filled password field does not show the password | PASS | OCR of the tab found the password: false |
| W27 | main | view | A page that copies the field into its text: the snapshot shows the password | INFO | OCR found it: true. Pausing Claude's view before filling is needed |
| W28 | main | Claude | Claude can neither see nor control the tab until the user resumes; revealing the password through Claude | NOT TESTED | this app has no Claude session or gateway; it only keeps a paused flag. Needs prototype 10 |
| W29 | main | fill | A changed route or peer just before filling, found by the route check | NOT TESTED | routes and peers on macOS are prototype 3; here a route is a proxy, and only the certificate check catches a change (T3, T4) |
| W30 | main | fill | Emergency access is never filled by auto | INFO | test app rule: refused: emergency access is never filled by auto |
| H1 | main | plain HTTP | A plain HTTP panel loads through its store's proxy | PASS | loaded; proxy targets ["panel.example.com:80"] |
| H2 | main | plain HTTP | Local network: auto never fills; one click fills on this connection | PASS | without a click: refused: plain HTTP: needs one click on this connection; with one click: filled: user name and password |
| H3 | main | plain HTTP | The next connection asks again: the click is never remembered | PASS | refused: plain HTTP: needs one click on this connection |
| H4 | main | plain HTTP | Confirmed peer: auto fills only after consent for the exact binding, and asks again when the binding changes | PASS | before consent: refused: plain HTTP: no consent for this exact binding; after: filled: user name and password; another route: refused: plain HTTP: no consent for this exact binding. Test app logic; the peer itself is not checked |
| H5 | main | plain HTTP | Another device takes over the address behind the same route (expected: Leyline cannot tell) | PASS | loaded, device B; filled: user name and password; the password reached ["plain-b/login/submit"]. Nothing in the page or the engine shows the change |
| H6 | main | plain HTTP | A required peer that cannot be read: no fill, even after a click | PASS | refused: plain HTTP with a required peer that cannot be read. In Leyline the connection itself is refused before loading (ADR 0008) |
| H7 | main | plain HTTP | VPN with a confirmed peer, saved local network, VPN without a required peer, unreadable peer: the real checks | NOT TESTED | needs prototype 3's route and peer checks on macOS; the cases above only test the rules of the table |
| H8 | main | plain HTTP | Plans, delegated work, background reads and connectors get no password | NOT TESTED | no gateway in this app; prototype 2 |
| L0 | main | learned | The person logs in once; Leyline keeps the form, not the password | INFO | fields 4, button Log in, landing /dashboard; the recipe holds the password: false |
| L1 | main | learned | Clear form, new connection: fills, submits once, and knows that it worked | PASS | worked: landed at /dashboard, status 200, no password on the page; logins at the server: 1; a second attempt on this connection is refused |
| L2 | main | learned | The form has changed: stops before filling | PASS | stopped: the form has changed; logins at the server: 0; a second attempt on this connection is refused |
| L3 | main | learned | Unclear: two login forms: stops | PASS | stopped: several login forms; logins at the server: 0; a second attempt on this connection is refused |
| L4 | main | learned | A slow form (2 s) within the wait: fills and works | PASS | worked: landed at /dashboard, status 200, no password on the page; logins at the server: 1; a second attempt on this connection is refused |
| L5 | main | learned | A very slow form (8 s) past the wait: stops without an attempt | PASS | stopped: no login form in time; logins at the server: 0; a second attempt on this connection is refused |
| L6 | main | learned | Several buttons, learned on a form with one: the form differs, stops | PASS | stopped: the form has changed; logins at the server: 0; a second attempt on this connection is refused |
| L7 | main | learned | Several buttons, learned on that form: presses the learned button and works | PASS | worked: landed at /dashboard, status 200, no password on the page; logins [true] |
| L8 | main | learned | The server rejects the login: one attempt, then stop; Leyline does not report success | PASS | stopped: landed at /login/submit, not /dashboard; logins at the server: 1; a second attempt on this connection is refused |
| L9 | main | learned | A redirect to another origin: stops | PASS | stopped: the page's origin is `https://other.example.com`; logins at the server: 0; nothing was filled |
| L10 | main | learned | An additional code is asked for: Leyline does not take it as success, a person goes on | PASS | stopped: landed at /login/submit, not /dashboard; logins at the server: 1; a second attempt on this connection is refused |
| L11 | main | learned | A self-signed certificate whose key was confirmed: works | PASS | worked: landed at /dashboard, status 200, no password on the page |
| L12 | main | learned | A changed certificate: nothing is filled or sent | PASS | stopped: the page did not load: failed: NSURLErrorDomain -999 |
| L13 | main | learned | Plain HTTP: never | PASS | the replay requires https before anything else |
| L14 | main | learned | Emergency access: never | PASS | stopped: never for emergency access; logins at the server: 0; nothing was filled |
| L15 | main | learned | Claude cannot start the login or see the password; Claude's view returns only after success | NOT TESTED | no Claude session in this app. The app keeps the view paused unless the outcome check passes |
| L16 | main | learned | How Leyline knows that a login worked | INFO | the page is at the bound origin and at the path where the person's own login landed, with status 2xx, and no password field holds a value. A panel that lands on the same path after a failure, or keeps the password in a script variable, is not detected |
| G3 | main | space store | ADR 0021 test 3: a sign-in in space A is reused by A's second resource, and never seen in space B or an own store | PASS | A1 asked true, user space-a-account; A2 asked false, user space-a-account; B1 asked true; own store asked true |
| G3b | main | space store | Site data of space A is not in space B: localStorage, IndexedDB, service workers, cookies, Basic login | PASS | A1 first visit Stored(local: "", idb: "", sw: "0", cookies: ""), again Stored(local: "A-local", idb: "A-idb", sw: "1", cookies: ""), Basic challenges 1; B1 Stored(local: "", idb: "", sw: "0", cookies: ""), Basic challenges 1 |
| G3c | main | space store | Service workers in WKWebView, as this app is built | INFO | registrations seen by A1 on its second visit: 1 |
| G7 | main | space store | ADR 0021 test 7: another page in the store signs in without a click (the documented cost), but cannot read another origin's cookies | PASS | signed in as space-a-account without a click; document.cookie []; reading the identity provider from the page: blocked |
| G4 | main | space store | ADR 0021 test 4: a second resource with the same origin in a space is refused for the store | PASS | `https://panel.example.com` is already used by Space A, resource 1 in this store. WebKit itself shares cookies between them (X1), so only this rule keeps them apart |
| G5 | main | space store | ADR 0021 test 5: a pulled change cannot move a resource into the store without local confirmation | NOT TESTED | needs the core's shared data and local confirmations |
| G6 | main | space store | ADR 0021 test 6: Sign out of space clears space A only; A asks again, B and the own store stay signed in | PASS | data removed, then the store removed after 6.7 s; A1 asked true, A2 asked true; A1 storage Stored(local: "", idb: "", sw: "0", cookies: ""), Basic challenges 1; B1 asked false (space-b-account); own asked false |
| G6c | main | space store | Sign out of space also clears the Basic login that the store's tabs used | PASS | data removed, then the store removed after 6.7 s; Basic challenges afterwards: 1. removeData(ofTypes: allWebsiteDataTypes) keeps the login (B6), and only removing the whole store clears it (B11), which a service worker delays by about 10 s (G6d) |
| G6b | main | space store | After Sign out of space, the identity provider's session is still valid on the server (a copied cookie works) | PASS | the copied session cookie, in a new store: valid. Clearing the store removes only the local state |
| G1 | main | Google | ADR 0021 test 1: embedded view with a real Google sign-in | PASS | manual, 2026-12-02: Google allowed the sign-in with the unchanged user agent, with no "browser may not be secure" or `disallowed_useragent` block. The session survived a restart, and Sign Out and Clear This Resource left an empty sign-in. **Not reached:** the Admin console, because the account has no Workspace or Cloud Identity domain; a Google Identity Services test page, with a redirect and with a pop-up |
| G2 | main | Google | ADR 0021 test 2: by inspection, the code never sets a user agent or Google's testing header | INFO | checked by run.sh with grep over Sources/ (row G2i). Detecting Google's block page: not built, NOT TESTED |
| G8 | main | Google | ADR 0021 test 8: system browser with a profile per space | NOT TESTED | not part of this run |
| G9 | main | Google | ADR 0021 test 9: pop-ups and ASWebAuthenticationSession | INFO | manual, 2026-12-02: no pop-up was reported. The embedded view was not blocked, so whether a pop-up is blocked like the tab could not be checked. ASWebAuthenticationSession was not tried. The shared store with a real Google sign-in is under [manual Google test](#manual-google-test), step 4 |
| G10 | main | Google | ADR 0021 test 10: Claude's view pauses on Google's sign-in origin | NOT TESTED | no Claude session in this app. Filling at any origin other than the bound one is refused (W10, W12, W15) |
| G11 | main | Google | ADR 0021 test 11: other mechanisms | NOT TESTED | none found or tried |
| G6d | main | space store | Removing a store after its tabs closed, with and without a registered service worker | INFO | without a service worker: data removed, then the store removed after 0.6 s; with a service worker: data removed, then the store removed after 10.3 s; with a service worker: data removed, then the store removed after 10.3 s; with a service worker: data removed, then the store removed after 10.2 s |
| P1 | persist | store | After a restart, A's store still has its cookies, localStorage and disk cache | PASS | loaded, device A, cookies [seen=A; sid_A=A-3], localStorage [A], cached A-2, ws [device=A;got=hello]; requests for cached.js: 0 |
| P2 | persist | store | After a restart, B's store has its own data and none of A's | PASS | loaded, device B, cookies [seen=B; sid_B=B-6], localStorage [B], cached B-5, ws [device=B;got=hello] |
| X2 | persist | store | After a restart, the shared store still serves both resources, and the own store stays apart | PASS | shared: [seen=A; sid_A=A-15]; own: [seen=A; sid_A=A-16] |
| B10 | persist | basic | Basic login after a restart, in the same store | INFO | challenges: 1 (asked again: forSession is not kept) |
| G3r | persist | space store | ADR 0021 test 3 after a restart: A's sign-in and site data persist, and stay out of B | PASS | A2 asked false (space-a-account); A1 storage Stored(local: "A-local", idb: "A-idb", sw: "1", cookies: ""); B1 asked false (space-b-account); own asked false; B1 storage Stored(local: "B-local", idb: "B-idb", sw: "1", cookies: "") |
| P3 | persist | store | Stores that WebKit lists after the restart | INFO | …000A, …000B, …00A2, …00A3, …00B7, …00B9, …00C0, …00D0, …00E0, …00F1, …00F3, …05A0, …05B0, …05C0, …05D0 |
| Z1 | cleanup | store | remove(forIdentifier:) removes every store of this app | PASS | before: 15, after: 0; errors: [] |
| G2i | inspection | Google | By inspection: no user agent, application name or request header is set anywhere in the app | PASS | searched Sources/ for customUserAgent, applicationNameForUserAgent, User-Agent, forHTTPHeaderField: none found |

## Loopback in the macOS shell

Added by hand on 2026-12-02; `run.sh --update` does not write this section,
so copy it back after a new run. The shell's web tab, not WebProbe, on
macOS 27.2.1 (26B131), with `platform/macos/scripts/ui-web.sh`: a synthetic
panel on a container's own address (OrbStack, no published port) and a
service on 127.0.0.1 and ::1 of this Mac that counts every request.

| Id | Test | Result | What happened |
|---|---|---|---|
| R1s, R2s | A loopback document in a web tab: the entry's URL, a frame, and the page moving the tab | PASS | the core refuses a loopback URL; frames to `127.0.0.1` and `localhost` and top-level moves to them were blocked; requests at the loopback service: 0 |
| R3s | An HTTPS page reaches 127.0.0.1, ::1 or localhost | PASS | fetch (`127.0.0.1`, `127.1`, `2130706433`, `localhost`, `[::1]`, `0.0.0.0`, HTTPS), an image and a WebSocket refused; the page's own origin answered 200; requests at the loopback service: 0 |
| R4s | A plain HTTP page reaches 127.0.0.1, ::1 or localhost | PASS | the same probes refused; requests at the loopback service: 0 |
| P1s | ⌘V in a page through the Edit menu | PASS | pasted into a text field of the page |

## Manual Google test

Run by a person on 2026-12-02, on macOS 27.2.1, with the app from `main`
(817e7bf), by the steps in [README.md](README.md#the-google-test-manual-opt-in).
No account, name or address is recorded.

| Step | Result |
|---|---|
| 1. `./run.sh google`, sign in | Google allowed the sign-in in WKWebView with the unchanged user agent: no "browser may not be secure" page and no `disallowed_useragent`. The account has no Workspace or Cloud Identity domain, so after the sign-in `admin.google.com` showed its normal chooser to sign in to an administrator account. That is not a block, but **the Admin console was not reached**. No pop-up was reported |
| 2. Quit, run again | still signed in: the session survived the restart |
| 3. Sign Out and Clear This Resource | worked at once. Status line: "Data and store removed. Reopened Google Admin." The page showed an empty sign-in |
| 4. `./run.sh google-shared` | after signing in on resource 1, resources 1 and 2 (one shared store) were both signed in, and resource 3 (its own store) showed an empty sign-in. **PASS** for sharing within one store and keeping an own store apart. Only one space was used, so this does not repeat the check between spaces (G3, with a synthetic identity provider) |

**Finding for the shell:** pasting with Cmd+V into Google's fields did not
work. WebProbe has no Edit menu, and AppKit sends Cmd+V to WKWebView through
the Paste item of the main menu. The real shell must have the standard Edit
menu, and pasting into a web tab must work.

## This app's data on disk after the first launch

```text
~/Library/WebKit/com.example.leyline-p4
~/Library/WebKit/com.example.leyline-p4/WebsiteData
~/Library/WebKit/com.example.leyline-p4/WebsiteData/Default
~/Library/WebKit/com.example.leyline-p4/WebsiteData/Default/salt
~/Library/WebKit/com.example.leyline-p4/WebsiteData/DeviceIdHashSalts
~/Library/WebKit/com.example.leyline-p4/WebsiteData/EnhancedSecurity
~/Library/WebKit/com.example.leyline-p4/WebsiteData/IndexedDB
~/Library/WebKit/com.example.leyline-p4/WebsiteData/LocalStorage
~/Library/WebKit/com.example.leyline-p4/WebsiteData/MediaKeys
~/Library/WebKit/com.example.leyline-p4/WebsiteData/MediaKeys/v1
~/Library/WebKit/com.example.leyline-p4/WebsiteData/MediaKeysHashSalts
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics/observations.db
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics/observations.db-shm
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics/observations.db-wal
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics/pcm.db
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics/pcm.db-shm
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics/pcm.db-wal
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceMonitorThrottler
~/Library/WebKit/com.example.leyline-p4/WebsiteData/SearchHistory
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/AlternativeServices
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/CacheStorage
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/Cookies
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/DeviceIdHashSalts
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/EnhancedSecurity
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/HSTS
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/IndexedDB
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/JavaScriptCoreDebug
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/LocalStorage
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/MediaCache
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/MediaKeys
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/MediaKeysHashSalts
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/NetworkCache
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/Origins
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/ResourceLoadStatistics
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/ResourceMonitorThrottler
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore/<store id>/SearchHistory
~/Library/Caches/com.example.leyline-p4
~/Library/Caches/com.example.leyline-p4/com.apple.e5rt.e5bundlecache
~/Library/Caches/com.example.leyline-p4/com.apple.e5rt.e5bundlecache/26B131
~/Library/Caches/com.example.leyline-p4/com.apple.e5rt.e5bundlecache/26B131/1D23F4B0F2441DDEFE368820089E5B75DFD697821BC4F7D35BFE095381DD01A7
~/Library/Caches/com.example.leyline-p4/com.apple.e5rt.e5bundlecache/26B131/66F0912AA78438E5311090580DDF2273C5DEE186425D8172891C23A0217658C6
~/Library/Caches/com.example.leyline-p4/com.apple.e5rt.e5bundlecache/26B131/B3F99F6FE95AD46FBAF0DF9E1B5C00F42883B16B0409D704ACDDE3F4D02A1574
~/Library/Caches/com.example.leyline-p4/WebKit
~/Library/Caches/com.example.leyline-p4/WebKit/AlternativeServices
~/Library/Caches/com.example.leyline-p4/WebKit/CacheStorage
~/Library/Caches/com.example.leyline-p4/WebKit/HSTS
~/Library/Caches/com.example.leyline-p4/WebKit/NetworkCache
~/Library/Caches/com.example.leyline-p4/WebKit/NetworkCache/Version 17
(15 store folders named by their identifiers)
```

## After remove(forIdentifier:) of every store

```text
~/Library/WebKit/com.example.leyline-p4
~/Library/WebKit/com.example.leyline-p4/WebsiteData
~/Library/WebKit/com.example.leyline-p4/WebsiteData/Default
~/Library/WebKit/com.example.leyline-p4/WebsiteData/Default/salt
~/Library/WebKit/com.example.leyline-p4/WebsiteData/DeviceIdHashSalts
~/Library/WebKit/com.example.leyline-p4/WebsiteData/EnhancedSecurity
~/Library/WebKit/com.example.leyline-p4/WebsiteData/IndexedDB
~/Library/WebKit/com.example.leyline-p4/WebsiteData/LocalStorage
~/Library/WebKit/com.example.leyline-p4/WebsiteData/MediaKeys
~/Library/WebKit/com.example.leyline-p4/WebsiteData/MediaKeys/v1
~/Library/WebKit/com.example.leyline-p4/WebsiteData/MediaKeysHashSalts
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics/observations.db
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics/observations.db-shm
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics/observations.db-wal
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics/pcm.db
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics/pcm.db-shm
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceLoadStatistics/pcm.db-wal
~/Library/WebKit/com.example.leyline-p4/WebsiteData/ResourceMonitorThrottler
~/Library/WebKit/com.example.leyline-p4/WebsiteData/SearchHistory
~/Library/WebKit/com.example.leyline-p4/WebsiteDataStore
~/Library/Caches/com.example.leyline-p4
~/Library/Caches/com.example.leyline-p4/com.apple.e5rt.e5bundlecache
~/Library/Caches/com.example.leyline-p4/com.apple.e5rt.e5bundlecache/26B131
~/Library/Caches/com.example.leyline-p4/com.apple.e5rt.e5bundlecache/26B131/1D23F4B0F2441DDEFE368820089E5B75DFD697821BC4F7D35BFE095381DD01A7
~/Library/Caches/com.example.leyline-p4/com.apple.e5rt.e5bundlecache/26B131/66F0912AA78438E5311090580DDF2273C5DEE186425D8172891C23A0217658C6
~/Library/Caches/com.example.leyline-p4/com.apple.e5rt.e5bundlecache/26B131/B3F99F6FE95AD46FBAF0DF9E1B5C00F42883B16B0409D704ACDDE3F4D02A1574
~/Library/Caches/com.example.leyline-p4/WebKit
~/Library/Caches/com.example.leyline-p4/WebKit/AlternativeServices
~/Library/Caches/com.example.leyline-p4/WebKit/CacheStorage
~/Library/Caches/com.example.leyline-p4/WebKit/HSTS
~/Library/Caches/com.example.leyline-p4/WebKit/NetworkCache
~/Library/Caches/com.example.leyline-p4/WebKit/NetworkCache/Version 17
```

## After run.sh removed the app's folders

```text
(nothing)
```
