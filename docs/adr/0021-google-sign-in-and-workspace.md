# 0021: Google sign-in and Google Workspace

- Status: accepted
- Date: 2026-12-02
- Accepted: 2026-12-02
- Related: [0004](0004-secrets.md), [0006](0006-gateway-and-plans.md), [0008](0008-sessions-and-routes.md), [0011](0011-connector-hub.md), [0012](0012-shared-views.md)

## Context

Many web services that people manage, such as hosting panels, offer **Sign in
with Google**. A person who works for several organisations signs in with a
different Google account for each one. Leyline must let them sign in on such
web resources, reuse that sign-in across the resources of one organisation,
and never let it reach another organisation's resources.

An organisation's Google Workspace is also something people administer, like a
device. That part comes after the MVP.

**Google blocks Google Account sign-in in embedded browsers.** Checked on
2026-12-02:

- [Guidance to developers affected by our effort to block less secure browsers and applications](https://developers.googleblog.com/2020/08/guidance-for-our-effort-to-block-less-secure-browser-and-apps.html) (2020-08-28): "Google Account sign-ins from all embedded frameworks will be blocked starting on January 4, 2021". It names the Chromium Embedded Framework (CEF) and embedded Internet Explorer.
- [Upcoming security changes to Google's OAuth 2.0 authorization endpoint](https://developers.googleblog.com/2021/06/upcoming-security-changes-to-googles-oauth-2.0-authorization-endpoint.html) (2021-06-29): embedded webviews were blocked from 2021-09-30. Views that implement or extend WKWebView "do not comply", and an affected request gets a `disallowed_useragent` error. The post also says that a website's own Google sign-in "may be impacted" when another developer's app shows it in an embedded webview. **This is the case of a panel with Sign in with Google in Leyline's web tab.**
- [OAuth 2.0 policies](https://developers.google.com/identity/protocols/oauth2/policies), section "Use secure browsers" (page modified 2026-08-05): a developer "must not direct a Google OAuth 2.0 authorization request to an embedded user-agent" under the developer's control, and every browsing environment must let the user verify the connection to Google.
- [OAuth 2.0 for iOS and desktop apps](https://developers.google.com/identity/protocols/oauth2/native-app) (no date shown): desktop apps "must open the system browser and supply a local redirect URI", use the client type **Desktop app** and a loopback redirect, and always use PKCE. Custom URI schemes and manual copying of the code are no longer supported. The `disallowed_useragent` error names WKWebView.

None of these pages names WebKitGTK or Qt WebEngine. Google's detection is not
documented, so **whether a given engine and service is blocked is a question
for a test, not for this ADR.** Leyline's web tabs are WKWebView on macOS,
WebKitGTK in the GNOME shell and Qt WebEngine (Chromium) in the KDE shell
([ADR 0008](0008-sessions-and-routes.md)).

## Decision

### Part 1: Google sign-in on web resources (phase 3)

#### A sign-in is shared within one space, never across spaces

- A resource can use the **[space web store](../glossary/working-on-connections.md#space-web-store)**: one persistent web store for its space, with the cookies and site data of every resource in that space that uses it. A Google sign-in made for Org A is then reused by Org A's web resources that use the store, and is never visible to Org B's.
- **Each space has its own store, and nothing in it ever reaches another space,** even in the same workspace, and even when two spaces use the same Google account. There is no store shared by all spaces and no global browser state.
- **A resource keeps its own store by default** ([ADR 0008](0008-sessions-and-routes.md#sessions)). Using the space web store is optional, per resource. Resources that need full isolation, such as a router or a BMC, keep their own store.
- Shared data can suggest that a resource uses the space web store. Each user confirms it locally, like an expected fingerprint. A pulled change never moves a resource into the store without that confirmation, because it widens what other pages can use.
- **Two resources in one space with the same origin (scheme, host and port) cannot both use the store,** because they would share cookies. Leyline refuses the second one and keeps it in its own store. This is the case of two devices with the same address in different locations of a space ([ADR 0008](0008-sessions-and-routes.md)).
- Routes, certificate trust and logins stay per resource. Leyline still checks the route and identity of every resource before it connects, whichever store it uses.

**What this costs within a space.** Isolation between spaces stays complete,
but within a space it is weaker than a store per resource:

- Every resource in the store, and every page that it loads, can start a Google sign-in, and gets the signed-in account **without a click** if the service allows it. A compromised or hostile panel in the space can therefore sign in to a service with the space's Google account, but not read another origin's cookies.
- Cookies of shared third parties, such as an identity provider, are shared by every resource in the store. So are the cache and other data that the engine keeps per store.
- Signing out of one service does not sign out of Google, and the other resources stay signed in.

#### Signing out of a space

**[Sign out of space](../glossary/working-on-connections.md#sign-out-of-space)** is one command. It
closes the space's web tabs that use the space web store, and clears that
store: cookies, storage and cache. Leyline then shows that the space is signed
out. Resources with their own store are not affected, and each has its own
command to clear it.

Clearing the store only removes the local state. **The sessions on Google's and
each service's servers stay valid until they expire or someone signs out
there,** and the command says so. For a resource that opens in the system
browser (approach b below), Leyline cannot clear the browser's data. It says
which browser profile holds the sign-in, and the user signs out there.

#### Why a pop-up does not solve it

Mail apps sign in to Google in a window that the system provides, and then get
a token for themselves. That is the right method for Part 2, but not for a
panel's own Sign in with Google:

- **The panel's session cookie must end up in the panel's own web view.** The sign-in at Google ends with a redirect to the panel, which then sets its cookie. A system authentication window keeps its own cookies: on macOS, [ASWebAuthenticationSession](https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession) (checked 2026-12-02) "opens the user's default browser if it supports web authentication sessions, or Safari otherwise". Its cookies are the browser's, or none if the session is ephemeral, and never those of Leyline's web tab.
- **The callback cannot be caught for a panel's domain.** An `https` callback (macOS 14.4 and later) needs a host that "must be a member of a domain associated with the app", through Associated Domains ([Callback.https(host:path:)](https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession/callback/https(host:path:)), checked 2026-12-02). Leyline does not own the domains of the panels that people manage. A custom-scheme callback does not help either, because the panel chooses its own redirect address.
- **A pop-up window that the page opens in Leyline is still an embedded view,** so Google's block applies to it as much as to the tab.
- On Linux there is no desktop portal for web sign-in. The [portal list](https://flatpak.github.io/xdg-desktop-portal/docs/) (checked 2026-12-02) has OpenURI, which opens a link in the default browser and returns nothing to the app, and an experimental Credential portal for WebAuthn credentials only.

#### Candidate approaches, decided by prototype 4

Prototype 4 tests these candidates, **for each shell and with each service that
the pilot needs**. This ADR decides none of them. More than one can be used: a
resource can use the first one that works for it.

| | Approach | Keeps | Loses |
|---|---|---|---|
| a | **The embedded view works for that service**: Google does not block the sign-in in that engine, for that service | everything: route and identity checks, the space web store, filling of other logins, Claude's view ([ADR 0012](0012-shared-views.md)) | Google can start blocking it at any time, so it must keep working without a release of Leyline: the tab detects `disallowed_useragent` or Google's block page and offers approach b |
| b | **The resource opens in the system browser**, in a separate browser profile per space if the browser allows Leyline to choose one | Leyline's route check before opening, the resource's context (notes, procedures, history), and the separation between spaces if profiles work | Claude's view and control of that tab, filling of logins and learned logins ([ADR 0004](0004-secrets.md)), Leyline's identity check and per-resource certificate trust (the browser's own checks apply), and the check that ties the tab to its route. Leyline cannot clear the browser's data |
| c | **Another platform mechanism that a test shows to work** and that Google's policy allows | to be measured | to be measured |

- **For approach b,** the test records, per browser, whether Leyline can choose a profile when it opens a link (for example by a command-line option) and keep it per space, and what happens when it cannot. Without a profile per space, the default profile mixes spaces, so Leyline warns before the first use and the user decides. Safari, Chrome, Firefox and the Linux defaults are tested. Opening links on Linux uses the OpenURI portal where the app is sandboxed.
- **The route check for approach b** covers only the moment of opening. The browser uses the system's routes, and the same address in another space can lead to another device. Approach b is therefore offered only for resources reached by a public name with a trusted certificate, not for a private address.
- **Approach b is never automatic.** The first time, the user chooses it for that resource, and Leyline remembers the choice locally.

**Ruled out, whatever a test shows:**

- **Working around Google's detection,** for example by faking a user agent, hiding that the view is embedded, removing headers or using Google's testing header. It breaks Google's policy, can stop working at any time, and would put Leyline's own users' accounts at risk.
- **Copying cookies from the system browser into Leyline's store,** or reading a browser's data in any other way. It is the same as reading another app's secrets ([ADR 0008](0008-sessions-and-routes.md#route-checks)).
- **Automating Google's sign-in page,** or filling in a Google password. Leyline fills only the bound origin of a resource ([ADR 0004](0004-secrets.md#web-logins)), and Google's sign-in page is never one. The person signs in, with a passkey or by typing.

#### Claude

- **Claude never signs in with Google, and never sees the sign-in.** When a tab in Claude's scope moves to Google's sign-in origin, Leyline pauses Claude's view and control of it, as before it fills a login ([ADR 0012](0012-shared-views.md)), and the user resumes them. This recognises one known origin and is best effort.
- Using the space web store gives Claude nothing more. It never gets cookies or browser storage ([ADR 0012](0012-shared-views.md)), and a new origin still stops control.

### Part 2: Google Workspace administration (after the MVP)

This is the direction for later work. **Nothing here is built in the MVP**, and
a separate decision starts it.

#### Scope

- **In scope:** a read-only connector for the Admin SDK **Directory API** (users, groups, organisational units, devices) and **Reports API** (audit activity and usage). An organisation's Google Workspace is a managed target, like a device. It passes the [scope test](../../AGENTS.md#scope-test): the work is done on it, Leyline has its context, and the result needs no other module.
- **Out of scope:** the content of mail, Drive, Calendar and Chat. That is mail and a wiki.

#### The connector

- It uses the Admin SDK through **typed tools** ([ADR 0011](0011-connector-hub.md)), with read-only scopes such as `admin.directory.user.readonly` first. Google advises choosing "the most narrowly focused scope possible" ([Directory API authorisation](https://developers.google.com/workspace/admin/directory/v1/guides/authorizing), checked 2026-12-02).
- **One OAuth client of the type Desktop app, in each organisation's own Google Cloud project.** Leyline ships no shared client and depends on no one organisation's setup. The client id can be named in the space's shared data. Google calls desktop apps public clients that "cannot keep secrets confidential", so the client secret is not treated as protecting anything, and is kept locally all the same.
- **Sign-in happens in a window that the system provides, as in a mail app,** and the token goes to Leyline itself. On macOS this is ASWebAuthenticationSession, which uses the default browser (macOS 10.15 and later). On Linux there is no portal for it, so Leyline opens the system browser, through the OpenURI portal where the app is sandboxed. Both use a **loopback redirect and PKCE**, as Google's page for desktop apps requires. A test must show how ASWebAuthenticationSession ends when the code arrives at a loopback address, since its callbacks match a custom scheme or an associated `https` domain.
- The **refresh token stays in the system keychain, per space**. Leyline gives the connector process of that space short-lived access tokens, or the refresh token only if the connector cannot work otherwise. No other space, connector or Claude ever gets it.
- **The domain and customer id are checked on every call** against the space. A token for another organisation is refused, also when the same person administers both.
- Readiness levels follow [ADR 0011](0011-connector-hub.md#readiness), with a test organisation.

#### Writes

- **Then narrow writes**, each in an approved plan ([ADR 0006](0006-gateway-and-plans.md)). Each write has an **inverse operation**, and **Leyline builds the preview** from a read of the current state, because the Directory API has no general dry run: `users.insert` and `users.update` have no such parameter (checked 2026-12-02). A small race between the read and the write remains, as for devices without a lock.
- **Destructive actions stay manual,** in the admin console: for example deleting a user or group, transferring or deleting data, wiping a device, and changing administrator roles, domains, single sign-on or two-step verification.
- Publishing and delegated work follow ADR 0006. A delegation names the connector, and never covers an action that this ADR keeps manual.

#### Ruled out

- **Domain-wide delegation.** One service account key could impersonate any user, which breaks [promise 2](../../AGENTS.md#two-promises). Google's [service account best practices](https://docs.cloud.google.com/iam/docs/best-practices-service-accounts) (checked 2026-12-02) say: "Avoid using domain-wide delegation if you can accomplish your task directly with a service account or by using the OAuth consent flow", because it "allows it to impersonate *any* user ... including super-admins".
- **Google's remote MCP servers.** Their [Workspace servers](https://developers.google.com/workspace/guides/configure-mcp-servers) (checked 2026-12-02) cover Gmail, Drive, Docs, Sheets, Slides, Calendar, Chat, Tasks and People, not the Admin SDK. They ask for approval of sensitive calls through MCP elicitation, not on Leyline's approval screen, and Leyline must be the only MCP server that its sessions load ([ADR 0011](0011-connector-hub.md)).
- **Community MCP servers for administration** that rely on domain-wide delegation.

#### An existing connector

A private connector that someone already has can be imported through the hub
([ADR 0011](0011-connector-hub.md#adding-a-connector)), provided it follows
the rules above: typed tools, a token per space, no domain-wide delegation,
domain and customer checks, and manual destructive actions. If it returns
confirm tokens, **Leyline redeems them only after approval**
([ADR 0006](0006-gateway-and-plans.md#connectors)). Its code stays in its own
repository ([ADR 0013](0013-repository-boundaries.md)).

#### The admin console

The Google admin console opens in the system browser, as in approach b,
because Google's sign-in is blocked in embedded views. Claude cannot see it.

## Consequences

- ADR 0008 gains the space web store as an option. ADR 0011 gains Google Workspace administration as a planned exception to its list of services.
- **Phase 3 needs at least one approach that works for the services in the pilot.** If none does, those services stay outside Leyline and the user signs in to them in a browser. The rest of phase 3 does not wait for it.
- A resource that opens in the system browser loses Claude's view and Leyline's identity check and filling. The interface says so where the resource opens.
- The space web store makes one Google sign-in reusable in a space, which is weaker isolation within that space. The [threat model](../threat-model.md) records it.
- Part 2 needs a test organisation on Google Workspace, and its own tests before any readiness level above 0.

## Rejected alternatives

- **One web store for all spaces:** a sign-in for one organisation would reach another's resources.
- **A store per resource only:** the user would sign in with Google again for every resource of a space.
- **Signing in to panels through a system authentication window:** its cookies and callback do not reach the panel's web view (see [above](#why-a-pop-up-does-not-solve-it)).
- **Domain-wide delegation, and Google's or community MCP servers for administration:** see [Ruled out](#ruled-out).

## What acceptance waits for

Accepted on 2026-12-02. This accepts Part 1 as far as it decides: the space web
store, what is ruled out, and the direction of Part 2. **Part 2, Google
Workspace administration, is not accepted by this decision: it still needs its
own separate decision.** What stays open or off:

- **Prototypes that gate acceptance:** none. This ADR decides none of the candidate approaches for Google sign-in. [Prototype 4](../prototypes.md#4-web-panels) decides, for each shell and service, whether the embedded view works (a), the system browser is used (b) or another mechanism works (c). On macOS with WKWebView, tests 1 to 4, 6 and 7 have a recorded result, but test 1 did not reach the Admin console or a Google Identity Services page. Test 2 passed by inspection only, and detecting the block is not tested. Test 9 did not reach a pop-up, and tests 5, 8, 10 and 11 are not tested. WebKitGTK and Qt WebEngine are not tested.
- **Parts that stay off until their own tests pass:**
  - Google sign-in on web resources: phase 3 needs at least one approach that works for the services in the pilot, on the macOS and GNOME shells. If none does, those services stay outside Leyline and the rest of phase 3 does not wait.
  - Part 2, Google Workspace administration: nothing is built in the MVP. A separate decision starts it, it needs a test organisation, and a test must show how ASWebAuthenticationSession ends when the code arrives at a loopback address.
- **Still open:** Google Workspace administration is an open decision in the roadmap: does it start after the MVP, as a read-only Admin SDK connector and then narrow approved writes, with no domain-wide delegation? A separate decision starts it. Which approach each service uses for Google sign-in is left to prototype 4, as the ADR says.
- **Other ADRs:** it relies on [ADR 0008](0008-sessions-and-routes.md) (proposed), which holds the space web store option and the route and identity checks, and on [ADR 0011](0011-connector-hub.md) (proposed), which lists Google Workspace administration as a planned exception. It points to [ADR 0012](0012-shared-views.md) (proposed) for pausing Claude's view and [ADR 0006](0006-gateway-and-plans.md) (proposed) for approved writes.
