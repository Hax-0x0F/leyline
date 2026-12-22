# Prototype 4 on macOS: web panels in WKWebView

A small test app (`WebProbe`) and synthetic local servers for the macOS part of
[prototype 4](../../docs/prototypes.md#4-web-panels). It tests what
[ADR 0008](../../docs/adr/0008-sessions-and-routes.md#sessions) asks of
WKWebView, the web login rules of [ADR 0004](../../docs/adr/0004-secrets.md#web-logins)
and the space web store of [ADR 0021](../../docs/adr/0021-google-sign-in-and-workspace.md).
It is **a throwaway test kit**: not the macOS shell and not core code.
`platform/macos/` does not use it.

```sh
./run.sh                # automated tests; prints the results
./run.sh --update       # the same, and replaces results.md
./run.sh google         # opt-in, manual: a person signs in to Google
./run.sh google-shared  # opt-in, manual: two resources share a store
./run.sh google-clear   # removes every store of the Google test
```

Needs macOS 26 or later, Xcode's Swift and `python3` 3.12 or later with
`openssl` on the `PATH`. Nothing runs on Linux: `run.sh` stops there, and CI
does not build the Swift package. Only one run at a time: two would share
the app's data folders. The build goes to `$TMPDIR/leyline-p4-build`, outside
the repository. [results.md](results.md) holds the last run,
with the macOS and Swift versions. The run takes about a minute and a half.

## What runs

`run.sh` makes a temporary folder, and removes it at the end:

1. `lab.py certs` makes a private CA, certificates that it issues, two
   self-signed certificates for the same name (`b`, and `b2` with a new key),
   and a client identity. They exist only in that folder, for one run.
2. `lab.py serve` starts every server on **127.0.0.1 only**, each on a port
   that the system chooses, with random synthetic passwords.
3. The app runs four times: `ats`, `main`, `persist` (a new process) and
   `cleanup`. Each writes its results.
4. `run.sh` lists the app's data folders after `main` and after `cleanup`,
   removes the app's own folders, stops the servers and writes the report.

| Server | What it is |
|---|---|
| `dev-a` | device A over HTTPS, a certificate from the private CA for `panel.example.com` and `panel2.example.com` |
| `dev-b` | device B, the same pages, a self-signed certificate that the control endpoint can swap for `b2` |
| `other` | `other.example.com`: another origin for frames and forms, a collector for leaked values, and a synthetic identity provider at `/idp/` |
| `mtls` | `mtls.example.com`, which requires a client certificate |
| `plain-a`, `plain-b` | devices A and B over plain HTTP |
| `proxy-a`, `proxy-b` | HTTP CONNECT proxies: the **route** of a resource. Only they know the names, and each maps `panel.example.com` to its own device |
| `control` | the test app reads the event log and changes routes and certificates here |

**Two panels with the same address** are resources A and B: both open
`https://panel.example.com/`, in their own store, through their own proxy,
and reach different devices. No name is ever resolved by DNS, so a request
that bypassed the proxy would fail instead of reaching the internet.

### How the app applies the rules

- **Store:** `WKWebsiteDataStore(forIdentifier:)` with a made-up UUID per resource, or per space for ADR 0021.
- **Route:** the store's `proxyConfigurations`, with one HTTP CONNECT proxy.
- **Trust:** the navigation delegate answers each server trust challenge from the resource's rules, per host and port: a private CA as the only anchor, or a pinned public key. A host and port without a rule get the system's default handling. TLS checks are never turned off.
- **Filling:** JavaScript in Leyline's own content world (`WKContentWorld`), which the page cannot see. The native side checks the frame (`WKFrameInfo.isMainFrame`), its origin from WebKit, the certificate of the page, the plain HTTP rule and once-per-connection before it sends anything into the page. The script checks the origin again, in case the page moved meanwhile.
- **A person** is simulated by a click on the page's button. Where the app asks the person to confirm something, such as Basic authentication, the test sets the answer.

## The Google test (manual, opt-in)

This is the only part that reaches a real service, and only when a person
starts it. **Run it in a normal terminal, not in herdr.** It uses its own app
bundle (`com.example.leyline-p4-google`), so its stores never mix with the
automated test's.

The app opens `https://admin.google.com` in a store of its own, with
an unchanged user agent and no proxy, trust rule or script of its own. It never
fills, reads, stores or logs a credential or any page content, and never takes
a screenshot. A pop-up that the page opens is shown in a window with the same
store. The person types everything.

1. `./run.sh google`. Sign in by hand. Write down whether Google lets you sign in, or shows a message such as "This browser or app may not be secure", "disallowed_useragent" or another block page, with its exact text. Note whether a pop-up appeared and what it showed.
2. Quit, then `./run.sh google` again. Are you still signed in?
3. **Sign Out and Clear This Resource:** it loads Google's sign-out page, removes the store's data and then the store, and opens the page again. Are you signed out? The status line says whether the store itself could be removed.
4. `./run.sh google-shared`. Resources 1 and 2 share one store, resource 3 has its own. Sign in on resource 1, then look at resources 2 and 3. Resource 2 should be signed in and resource 3 not. Quit and run it again to check that this lasts.
5. `./run.sh google-clear` removes all of it from this Mac.

Report the answers. A person ran it on 2026-12-02, on macOS 27.2.1: Google
allowed the sign-in, it survived a restart, clearing the resource worked at
once, and the shared store worked within one store. The Admin console was not
reached, because the account had no Workspace or Cloud Identity domain. The
details are in [results.md](results.md#manual-google-test).

## Results

See [results.md](results.md) for every test. Each result means:

- **PASS / FAIL:** the rule held or did not, on macOS 27.2 with WKWebView.
- **INFO:** what WebKit did, where the ADRs need the fact rather than a pass.
- **NOT TESTED:** it needs something this kit does not have, which the row names.

Some PASS rows test only this app's own logic for a rule, such as the plain
HTTP consent table, and the row says so. They show that WebKit gives the shell
what it needs to apply the rule, not that the rule is right.

### What WKWebView does on macOS 27.2

- **ATS blocks per-resource trust.** Without `NSAllowsArbitraryLoadsInWebContent` in the app's Info.plist, WKWebView refuses a certificate that the delegate accepted (NSURLErrorDomain -1200, both for the private CA and the pinned key), and refuses plain HTTP (-1022). With the key, the delegate decides, and a host without a rule still gets the system's checks (T1). Per-domain ATS exceptions are fixed at build time, so they cannot cover panels that people add.
- **Stores are apart.** Each store has its own cookies, localStorage, IndexedDB, service workers, HTTP cache and Basic login, and they persist across launches. On disk they are in `~/Library/WebKit/<bundle id>/WebsiteDataStore/<store id>/`, with the cookies in `Cookies/Cookies.binarycookies` and the cache in `NetworkCache/`. The default store's data is in `~/Library/WebKit/<bundle id>/WebsiteData/` and `~/Library/Caches/<bundle id>/WebKit/`, and this app leaves it empty.
- **Routes:** all of a store's traffic, WebSockets included, goes through its proxy, and nothing falls back to a direct connection when the proxy is down. **Except loopback:** `127.0.0.1` and `localhost` always go direct (R1, R2), and a plain HTTP page can reach a service on 127.0.0.1 (R4). An HTTPS page cannot, because of mixed content (R3). Local tunnels for other resources ([prototype 15](../../docs/prototypes/12-to-16.md#15-jump-hosts-gates-jump-hosts-in-adr-0008)) are therefore reachable from any plain HTTP panel.
- **Connections are reused.** A changed route or certificate takes effect only on a new connection: WebKit keeps an open one, also for a new tab of the same store (T2, T5). On every new connection the delegate is asked, and a refusal is not remembered (T6 to T8). Two stores never share a connection, so one store's trust decision never covers another (T9).
- **Client certificate:** an identity imported with `kSecImportToMemoryOnly` works, with no keychain (C1).
- **Basic authentication:** with persistence `.forSession`, the login goes to the protected path's requests only, not to other paths or origins (B1, B2). It stays in the store for the life of the process: after closing the tab, with a new store object, and after `removeData(ofTypes: allWebsiteDataTypes)` (B3, B4, B6). It is gone after a restart (B10) and after `remove(forIdentifier:)` (B11). With `.none`, the delegate is asked for every request (B7), so Leyline can keep the login in memory and decide when it ends.
- **Removing a store fails while a service worker keeps it in use** ("Data store is in use (by network process)"), also after its tabs closed and its data was removed. In six tries this lasted 10.2 to 11.3 s, against 0.5 s without a service worker (G6d). Sign out of space therefore removes the data, closes the tabs and retries the removal until it works. Only then is the Basic login gone too (G6, G6c). Using Basic authentication with persistence `.none` would avoid the cached login altogether.
- **Store class methods crash** (`allDataStoreIdentifiers`, `fetchAllDataStoreIdentifiers` and `remove(forIdentifier:)`, EXC_BAD_ACCESS on WebKit's `WebsiteDataStoreIO` queue) if the process has not made any data store yet. Making one first avoids it (S00).
- **Pasting needs the Edit menu.** In the manual Google test, Cmd+V into Google's fields did not work: WebProbe has no Edit menu, and AppKit sends Cmd+V to WKWebView through the Paste item of the main menu. The real shell must have the standard Edit menu, and pasting into a web tab must work.
- **What the page can read once a field is filled:** everything. Its own scripts read the value and get the input events, and can send it at once, before anyone submits (W3, W22). A capture listener in Leyline's world can block a submission to another origin by a button (W19), but not `form.submit()` from a script (W20). A snapshot shows a password field as dots, unless the page copies the value into its text (W26, W27).

### Not tested here

The CHR lab's WebFig: the lab has no published ports or tunnel for this Mac
([labs/chr/README.md](../../labs/chr/README.md#commands)), and changing that
is out of scope. Real route and peer checks (prototype 3), anything with
Claude or the gateway (prototypes 2 and 10), the native windows for Basic
authentication and consent, the Google Admin console with an administrator
account, a Google Identity Services page with a redirect and a pop-up, and
ASWebAuthenticationSession.

## Files

| File | |
|---|---|
| `run.sh` | builds the bundles, runs the lab and the phases, writes the report |
| `lab.py` | certificates, servers, proxies, control endpoint and report; standard library only |
| `Sources/WebProbe/` | the app: `Tab.swift` (store, route, trust), `FillScript.swift` and `Filler.swift` (filling), one file per group of tests, `Google.swift` (manual test) |
| `results.md` | the last run, written by `run.sh --update` |
