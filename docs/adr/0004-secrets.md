# 0004: Secrets stay in vaults

- Status: accepted
- Date: 2026-12-01
- Updated: 2026-12-02 (accepted the same day), 2026-12-04
- Note: the `sudo` shortcut stays off until it passes its own test in a shell's terminal. Kerberos and SSH certificates stay off on each platform until they pass there. The `bw` tests must pass on Linux before a release for Linux.

## Context

KeePassXC is a common personal vault and Vaultwarden, through `bw`, a common
shared one. Both must work well from the first version. A KeePass database may be
generated from another source and must then never be edited.

Teams mix personal accounts, shared accounts with a shared password, and shared
accounts that each person opens with their own SSH key. Some use Kerberos
tickets or short-lived SSH certificates, and many do not. Some systems need a
password for `sudo` and others do not. Accounts are often not standardised yet,
so people must be able to work without changing the servers or the shared data
first.

## Decision

### References

Shared data holds references, never values:

| Provider | Reference | Notes |
|---|---|---|
| `keepass` | database alias, entry UUID, field | The alias maps to a path locally |
| `vaultwarden` | item UUID, field | Read through `bw` by id, never by name |
| `local` | slot name | Each person maps the slot locally: to a vault entry, Keychain or Secret Service item for a secret, or to a key or certificate in the agent for SSH |
| `ssh-agent` | public key fingerprint | SSH keys only. The same key for everyone. Only that key is offered to the target |

Names are for people. Leyline never uses one to choose a secret by itself. In
the picker, a person can search by name, and Leyline stores the id. If a generated
database derives its UUIDs from entry names, a rename changes the UUID.
Leyline then reports a missing reference and never guesses a match.

### Accounts and logins

A **login** is one account and **one method** for logging in: a password, an
SSH key, an SSH certificate or a Kerberos ticket. It can also have the
account's password for `sudo`. None of these methods is required anywhere.
Without a chosen method, the key is used if there is one, and otherwise the
password. A password is read only when it is needed. Parts of two
logins are **never combined**, for example a shared user name with someone's
personal password. That also applies to inherited values.

Shared data can suggest a login:

| Case | In shared data | On each person's computer |
|---|---|---|
| Personal account | `account: personal`, a slot and, for SSH, optionally a method | the slot's user name and one or more methods, with a preferred one; it can differ for one resource |
| Shared account, shared secret | `account: shared`, usually a user name, and a secret reference. Without a user name, the vault item's own is used, or the picker opens | access to that vault |
| Shared account, personal key | `account: shared`, a user name and a `local` key slot | their own key or certificate in the agent |

If shared data names a method that the person's slot does not have, nothing is
sent and the picker opens. Without one, the slot's preferred method is used.

Decided on 2026-12-02, after [prototype 5](../../prototypes/05-logins/README.md):

- **A shared login with only a user name**, and no secret or key, is never completed with the person's own key or password, because that would combine two logins. Nothing is sent, and the picker opens with the user name filled in.
- **If the vault item has a user name that differs from the shared login's**, the secret may belong to another account. Nothing is read or sent, and the picker opens.

A suggestion is optional. **Each person's own choice replaces the whole login.**
That choice stays local, so nobody has to standardise accounts first. Several
access entries can offer different logins for one resource. Leyline never
switches between them by itself.

### Choosing a login: auto, picker, manual

After the route and identity checks, Leyline offers three ways in this order.
**Log in as…** opens the picker at any time, and manual entry is always
available there.

1. **Auto** uses the first of these that exists:
   - the login that the person chose for this access entry,
   - the suggestion in shared data,
   - for SSH, the person's local default user name and method for the space, normally a key, which they can change for one resource.

   The choice remembered for this access entry runs without asking while its
   binding is unchanged. For the other two, the person confirms the first use
   on each target with one click. **Auto uses one method and
   offers only its one key, certificate or ticket.** When no method is chosen
   for SSH, that is the login's key. It uses a password only if that is the
   chosen method, or if no method is chosen and the login has no key.
   **If the first one that exists cannot be used**, for example because its
   vault is locked or its item is missing, auto stops there and never goes on
   to the next one (decided on 2026-12-02).
2. **Picker:** a native search of KeePassXC, Vaultwarden, the keys and certificates in the agent, and the person's Kerberos tickets. Likely matches come first, such as a login used in the same space, but a person always chooses. The choice is for this time only, or is remembered for this access entry. Elsewhere in the space it is only a suggestion, and its first use on each target needs a click.
3. **Manual:** the person types a user name, and then types a password or chooses a key, certificate or ticket. It needs no vault item and no setup on the server.

- If auto has nothing to use, the vault is locked, an item is missing, or a ticket or certificate is missing or has expired, nothing has been sent to the target. Leyline offers to unlock the vault, the picker or manual entry.
- **If the server rejects a login, Leyline stops after that one attempt, shows the error and opens the picker.** It never goes on by itself to another method, the login's password, another key or another account, because more attempts can lock an account. It sends nothing more until the person chooses a login or tries again.
- Helpers give the picker names, user names, URLs and ids, but no secret values. A tool such as `bw` may still return full items to its helper. Claude never gets the picker's contents.
- **A typed password stays only in memory,** for this connection, its account and its `sudo`. Leyline clears it on disconnect, on lock or after the idle timeout, and never saves it by itself. Reconnecting needs it again. Clearing memory is best effort. After a successful login, the person can link an existing item. Leyline offers to save a new one only once that way of saving has passed its tests ([ADR 0009](0009-assisted-entries.md)).
- A program that cannot take a password safely, such as WinBox, gets none, whichever way the login was chosen.

These rules also apply to plans, delegated work and Claude's reads. If a ticket or certificate
expires during them, the next login stops, and no other method is tried. An
open SSH session can outlive its ticket or certificate.

### Web logins

By default, **Leyline fills in the login and the person submits it.** Without a
learned login (below), Leyline never clicks a button, presses Enter or submits
the form, because it cannot reliably find the right control.

- **Filling already gives the password to the page.** Its scripts can read and send it before anyone clicks. Submitting by hand is therefore not a safety check: the route, peer, identity, origin and binding are all checked **before** filling.
- Auto fills a form only if it clearly finds the visible login fields, in the top-level page, at the bound origin (scheme, host and port), with a form that submits to the same origin. A script can still send the data elsewhere. If the user name and password are on separate pages, the same checks are made for each.
- If the fields are not clear, the user clicks in a field and chooses **Fill here**. The same checks apply, with one difference (decided on 2026-12-02): the field may be in a frame whose origin is exactly both the top-level page's origin and the bound origin. Every other check is unchanged. **Leyline never fills a frame of any other origin**, and auto still fills only the top-level page. Prototype 4 found that WebKit gives the native side each frame's origin and whether it is the main frame ([results](../../prototypes/04-web/results.md), W14 and W15 on macOS 27.2, checked on 2026-12-02). Those tests ran under the earlier rule, so they must be run again for a same-origin frame.
- Auto fills a login once per connection. **If a login form appears again, it does not fill it again** and offers the picker, because it may not be able to tell whether the server rejected the login.
- For a login window of the HTTP protocol itself, such as Basic authentication, Leyline fills in its own native window and the person confirms it. Prototype 4 checks how long each web engine then keeps and resends the login.
- Claude's view and control of the tab stop before filling, and stay paused until the user resumes them. Claude cannot fill in or submit this login, or reveal its password ([ADR 0012](0012-shared-views.md)).

#### Learned web logins

These are part of the first version, which **waits until they pass their own
tests in prototype 4**. They are off by default. The user turns one on for one
panel and account, then logs in once. Leyline stores the fields and the button
locally, without the password. It can then fill in **and submit** that login,
but Claude never can. All of these must be true:

- The panel uses HTTPS, with a confirmed identity. This also works with a self-signed certificate whose key the user has confirmed. The route, origin and binding match, and the form has not changed. **This never applies to plain HTTP.**
- It is not emergency access, and needs no additional code or other action by a person.
- It is the first attempt on that connection. After an error or any difference, Leyline stops and a person logs in.

Claude's view and control of the tab stop before filling. They return only when
Leyline has confirmed that the login worked and the password is no longer on
the page. Otherwise, the user decides. A compromised panel can still read the
password, as it can with a manual login.

#### Plain HTTP and other targets without a verifiable identity

A confirmed VPN peer shows which end of the tunnel is used, and the tunnel
encrypts the traffic up to that point. Together with the right address, it
makes reaching another site by mistake much less likely. **It still does not
prove which device answers.** Beyond the tunnel, another device can have or
take over the address, and plain HTTP can be read or changed.

| Route | Vault password |
|---|---|
| A VPN whose peer Leyline has confirmed | After a warning, the user consents once for the exact binding. Auto can then fill it in, after checking the route and peer again each time. Any change to the binding asks again |
| A local network, even a saved one, a VPN whose peer is not required, or any route through a jump host | The route must pass its checks. Leyline never fills in the password by itself. The picker suggests the account used last and shows a warning, and **one click fills it in, for each connection**. The user can also choose another account or type the login. Consent is never remembered |
| A route whose required peer cannot be read | The connection is refused ([ADR 0008](0008-sessions-and-routes.md)) |

If a VPN peer is not required but Leyline can still confirm it, the first row
applies, except through a jump host. A jump host can read and change plain
HTTP. The route or peer can change between the check and the filling, so a
small risk remains. **Claude's plans and delegated work never use a password for these targets.**
Background reads and connectors do not either, until their own decision.
WinBox never gets a password from Leyline.

### Kerberos and SSH certificates

Both are optional, and for SSH only. Kerberos for RDP, web panels and other
protocols needs its own decision. At first, **Leyline only uses a ticket or
certificate that the person already got with their own tool**, such as `kinit`
or their SSH CA's client. It never gets or renews one, and never asks for the
password used to get it. If one is missing or has expired, Leyline says so.

#### Kerberos

- A login uses one principal, from the one ticket cache that the person chose locally. Leyline never uses another principal or cache instead. Several realms can be used at once.
- The service ticket is for the host name in the access entry or chosen locally. That name is part of the binding, and is never found by reverse DNS. With only an IP address, Kerberos is not available. The connection must still go to the address that was checked.
- **The SSH host key check stays**, and GSSAPI key exchange is off, so Kerberos never replaces the check. Delegation is off, so no ticket is forwarded to the server.
- Getting a service ticket can contact the realm's key distribution center (KDC), which the system's Kerberos configuration chooses. **Leyline's route check for the target does not cover that traffic.** It can show the principal and the service name to another network. Prototype 5 tests KDCs with overlapping addresses.

#### SSH certificates

- The person chooses a certificate identity locally: the CA key's fingerprint, the key id, and the principals, critical options and extensions. Leyline accepts only a user certificate that matches, has a valid signature and is valid now. If several match, it uses the one that expires last. Its private key must be available, normally in the agent.
- **A renewed certificate can have a new key and serial number, so the binding uses this identity, not the key's fingerprint.** If any part of the identity changes, Leyline asks again.
- Only the certificate is offered, never its plain key as another attempt. Leyline can check that the certificate is valid, but only the server decides whether its principals may use the account.
- This covers **user** certificates. Trusting an SSH CA for **host** certificates is a separate decision for [ADR 0008](0008-sessions-and-routes.md), which now checks host keys only.

OpenSSH has `GSSAPIAuthentication` and `GSSAPIDelegateCredentials`, which are
both off by default, and `CertificateFile`, which needs its private key
separately ([manual](https://man.openbsd.org/ssh_config.5) and the macOS
manual page, checked 2026-12-01). With more than one certificate file, it
tries them in sequence. `IdentitiesOnly` limits which identities it uses.
Whether these options can enforce every rule above, with each supported build
and ticket cache, is **not tested**. Prototype 5 decides. If a rule cannot be
kept, that method stays off on that platform.

### Emergency access

An access entry can have `emergency: true`. It must have its own login, so it
never uses an inherited one.

- **Auto, reconnecting, background reads and connectors never use it**, and Leyline never suggests its login for another entry. After a failed login, it is listed apart from the normal choices, and only a person can choose it.
- **A person confirms every new connection**, on a screen that shows the target, the account and that it is for emergencies. The choice is never remembered for auto. A read grant alone is not enough. A plan's approval can confirm the connections of that plan, but only if its screen shows the emergency account. A delegation never can ([ADR 0006](0006-gateway-and-plans.md)).
- The local log records each use, without the secret. The device's own log and alerts still matter. Leyline reminds the person that their rules may require changing the password after use.
- **The mark only adds limits.** Each computer remembers it. If shared data removes it, or moves the same login to another entry, the limits stay until the person confirms the change locally. Even then, auto does not use the login until the person chooses it again.
- Leyline recognises the account by its resource, user name and secret reference or key. **It cannot recognise the same account through another vault item, a typed password or another program.** It also cannot protect a computer that never saw the mark. Nothing here replaces limits on the device itself.

### `sudo`

A key, certificate or ticket does not replace a password that `sudo` asks for.
`sudo` uses the password of the account that logged in. It is optional: some
systems use `NOPASSWD`, for all commands or only for some. If `sudo` needs a
password and the login has none, the same choices apply: the picker, limited
to this account, or typing it.

In a terminal, **Insert account password** is a shortcut that the user presses.
**It stays off until it passes its own test** in a shell's terminal
([prototype 5](../prototypes.md#5-secrets-equal-priority-keepassxc-and-bw)):

- It sends the password of this session's account, and only to the active session. It **never adds Enter**: the user presses it after checking the prompt. A password with control characters, such as a line break, is refused, because it could act like Enter.
- The first use of a password for `sudo` on a target needs its own binding, whichever method was used to log in. A typed password needs the same confirmation, but is not saved.
- **Leyline never inserts it because of text on the screen.** The server controls that text and can fake a `sudo` prompt.
- After delegated work on the resource, the next use also shows the warning about Claude's earlier work and asks for separate consent, as in [ADR 0006](0006-gateway-and-plans.md#sudo-in-plans). Further delegated work there asks again.
- Claude's view of the session stops before the password is inserted, and stays paused until the user resumes it ([ADR 0012](0012-shared-views.md)). Before resuming, the user clears anything that should not be seen.
- **Leyline cannot know which program reads the password.** After `ssh`, `su` or a container shell inside the session, it can be another host or account. The shortcut shows the original target and account, and says this. A compromised server can also take the password. In a normal shell, the text is visible but does not run until someone presses Enter.

How Claude uses `sudo` is in [ADR 0006](0006-gateway-and-plans.md).

### KeePassXC

- KDBX is **read-only by default**, and always for generated databases. [ADR 0009](0009-assisted-entries.md) covers adding entries to databases that people edit by hand, which is a requirement. Each such database is enabled locally. Leyline never changes or deletes existing entries, or merges databases. **The ban on merging stays until the tests are done.** It is reconsidered only if KeeShare fails its tests and `keepassxc-cli merge` passes all of its own, and lifting it needs a change to this ADR.
- The first candidate reads KDBX in a small helper process that holds the unlocked database. `keepass-rs` (MIT) reads KDBX3 and KDBX4 and has an optional challenge-response feature. Key files, KDFs, the released version and its maintenance still need checking.
- `keepassxc-cli` (2.8.0 checked locally) supports key files and YubiKey, but `show` takes an entry name or path, not a UUID. It is a fallback only if it can resolve an entry unambiguously.
- The KeePassXC browser protocol looks up logins **by URL**. It cannot select a given entry for SSH or RDP, so it is at most a later option for web logins. Whether a third-party app may use it was not established.
- **KeeShare** is the first candidate for adding entries: KeePassXC imports them from a separate file that only Leyline writes ([ADR 0009](0009-assisted-entries.md)).
- `keepassxc-cli` reads KeePassXC's configuration when it starts, and may update an old one. A helper always gives it a separate home and configuration directory. Confirm in a prototype that it does not use the user's own.
- An entry in the recycle bin keeps its UUID. Leyline reports it as deleted and never uses its secret.
- SSH keys that KeePassXC adds to the agent work through the `ssh-agent` provider. KeePassXC's agent and Secret Service integrations still need checking in its documentation.
- Leyline opens its own copy of the database, so KeePassXC does not need to be unlocked, and locking KeePassXC does not lock Leyline. Leyline has its own lock and idle timeout. After the file changes it reloads, and asks for the password again if it must.

### Vaultwarden

- Only a helper process runs `bw`. The session key stays in its memory and reaches only `bw`. The master password is never an argument or a file.
- Unlocking or locking Leyline must not disturb another `bw` session. Decided on 2026-12-02, after [prototype 5](../../prototypes/05-bw/README.md) passed on macOS 27.2.1 with `bw` 2026.11.1 and Vaultwarden 1.37.5:
  - **A separate `BITWARDENCLI_APPDATA_DIR` and `HOME`** for Leyline's `bw`, and an environment built from nothing, so that the person's own `BW_SESSION` and settings never reach it.
  - **One `bw` folder for each Vaultwarden account**, inside Leyline's own, named by a digest of the server and the account (decided on 2026-12-04). `bw` stays logged in to one account in its folder, so two accounts never share a login or a cache, and a remapped vault starts logged out. A folder that is no longer mapped stays until the person removes it ([local state](../../core/docs/local-state.md)).
  - **The master password goes through a pipe** (`--passwordfile /dev/fd/N`), never `--passwordenv`.
  - **The session key goes only in `BW_SESSION`**, never in `--session`, because other local users can read a process's arguments. A process of the same user can still read the environment.
  - **Always `--nointeraction`**, with stdin closed, so that a locked vault or an invalid key fails instead of waiting for a password.
  - **Items are read by id, and Leyline checks that the returned item has that id.**
  - **Never `bw serve`**, because any local process can reach its port.
- A copy of the `bw` folder made while it is unlocked, together with the session key, still opens the vault after a lock. The key therefore stays only in the helper's memory.
- **Open question:** how Leyline trusts a Vaultwarden server with a self-signed certificate. `bw` refuses plain HTTP. In prototype 5 it accepted a throwaway CA through `NODE_EXTRA_CA_CERTS`. Other ways were not checked.

### Binding

- The first use of a secret asks the user to bind it to its exact use: workspace (with its mode and location), resource, access, protocol, address and port, route and peer, account. It also covers the target identity (SSH host key, TLS identity), login method, secret reference, purpose (login or `sudo`) and emergency mark. The first use of a key, certificate or ticket is confirmed and bound in the same way: a key by its fingerprint, a certificate by the identity described above, and a ticket by its principal, cache and service name. A local slot is bound to the item or key that it points to, so a new mapping asks again.
- The binding is stored locally. **If any part changes, Leyline asks again before it reads the secret or uses the key, certificate or ticket.** Pulled data can never renew a binding.
- A target without a verifiable identity, such as plain HTTP, needs an explicit warning and consent, as described in [Web logins](#web-logins). A route or peer check alone does not prove identity.
- Values are passed by pipe or file descriptor where the program allows it. They never go into arguments, logs or the workspace. A program that only accepts arguments, such as WinBox, gets no password from Leyline.

## Decided on 2026-12-02, not built yet

The maintainer decided these while the core's secrets were planned. Nothing
here is built yet.

- **Vaultwarden references** can name an optional vault alias, which each person maps locally to a server and an account, so a team can use more than one server or account.
- **Fields:** only a password and protected or hidden fields are read as secrets. Notes, TOTP codes and plain visible fields are refused. A user name is only compared, never sent as a secret.
- **A self-signed Vaultwarden server:** each person chooses a CA file locally for each vault. It is given only to `bw`, through `NODE_EXTRA_CA_CERTS`. This answers the open question in [Vaultwarden](#vaultwarden).
- **The `bw` program** is a path in Leyline's settings, with the Homebrew path suggested. Leyline keeps no hash of it, so updates need no action. Leyline refuses a `bw` file, or a folder on its path, that other users can write, and shows the `bw` version in the settings.
- **One helper process for each vault, alive while the vault is unlocked.** The KDBX helper keeps the opened database, and the `bw` helper keeps the session key. A helper gives the core only metadata (titles, user names, ids and field names, never values), and delivers a value only to its approved target. **The core never holds a vault's password after unlocking.** Locking ends the helper, and its memory goes with it. keepass-rs is used at one exact version, and its known risks are documented. (This replaces an earlier decision of the same day, that the KDBX helper ends after each read.)
- **Locking:** vaults lock after a time without a vault read, when the screen locks or the person logs out, when the computer sleeps, and when a person locks them. Locking ends each vault's helper. Open sessions continue. Changed on 2026-12-02: the idle time is a local app setting of 1 to 240 minutes, 15 by default, never shared data. Screen lock, logout and sleep always lock, and no setting turns that off.
- **Quick unlock:** the design for macOS was [decided on 2026-12-03](#decided-on-2026-12-03-quick-unlock-on-macos). It is built ([macOS: Quick unlock](../../platform/macos/docs/quick-unlock.md)). Without it, unlocking takes the password the person types.
- **After a rejected login, the stop is kept on this computer.** After a restart, nothing tries again by itself: not a reconnect, a background read, a connector or Claude. A person's click is a new attempt, and clears the stop.
- **Emergency access with a personal login:** Leyline remembers both the slot name and the vault item it pointed to. If either matches, the limits stay. An emergency account is recognised for its resource only, as [Emergency access](#emergency-access) says.
- **Local state,** such as choices, bindings and emergency marks, is stored in the platform's keychain: the Keychain on macOS, and Secret Service or KWallet on Linux. It is never a plain file. It holds no secret values.
- **A login that is inherited from a level that cannot be read** stops auto, and the picker opens.
- **Confirming a binding and the first use on a target** are one screen and one click.
- **User names are compared exactly,** with case, for example between a shared login and a vault item.
- **A typed password** is passed from the shell to the core at once, and the shell clears what it can. The core holds it in memory only. This is best effort, and the [threat model](../threat-model.md) says so.
- **For development:** tests use small synthetic KDBX files committed with clearly fake passwords and how to make them again. `zlib-rs`, which keepass-rs needs, is allowed as a single crate exception under the Zlib licence, with the reason next to it.

## Decided on 2026-12-02, after the review of the core's secrets

The coordinator decided these while fixing the findings of an independent
review of the core's secrets. They are built. The maintainer may revisit
them.

- **Local state is found by its location, never by shared data.** The keychain item is named by where this computer opened the workspace, which the person chose. The workspace id and mode, which a pull can change, are kept inside the state. If they changed, or the folder moved (a second item names where each workspace id was last opened), the state is carried over: emergency marks, stops, choices and mappings stay, and **every binding is dropped**, because each names the old place. Nothing is then used without a person confirming it again, and the shell says why. Without this, a pull that changed the workspace id started from an empty state and lost the emergency limits that [Emergency access](#emergency-access) promises. Treating a changed identity as unreadable until a person confirms was also possible. Carrying over was chosen because it keeps every limit without blocking work, and dropping the bindings already makes a person confirm each use. **A limit remains:** if the folder moves and the id changes before Leyline opens it again, nothing ties the two together, and the workspace starts empty, as on a computer that never saw the mark.
- **A password reaches an SSH target only after its host key was confirmed in the same flow.** The core refuses an SSH password, from a vault or typed, when the target's identity is not a confirmed host key, before anything is read. The shell reports a confirmed host key for one connection, address and port (known to this person, or confirmed on first use), and only that report gives the target an identity, so a host key cannot be passed along without the confirmation. A key, certificate or ticket sends no password, and keeps its own rules.
- **The picker never combines a user name from one account with a password from another item.** A vault item chosen in the picker is used with its own user name, and so is a remembered choice of one. An item with another user name or with none opens the picker again. A person who wants another combination types it in manual entry.
- **The `bw` program check** also refuses a file or folder whose access control list lets other users write it (on macOS, while on Linux the mode bits already show a POSIX ACL's mask). It also checks the interpreter that `bw` runs with (`node`, from its `#!` line, or the one `env` finds in `bw`'s own `PATH`) in the same way as `bw` itself. The JavaScript files that `bw` loads are not checked.

## Decided on 2026-12-03: quick unlock on macOS

**Proposed and accepted by the maintainer on 2026-12-03, with every
recommendation of the proposal. Built on 2026-12-04
([macOS: Quick unlock](../../platform/macos/docs/quick-unlock.md)), with the
clarification [decided on 2026-12-04](#decided-on-2026-12-04-by-the-maintainer).** It is meant
for phase 3's first useful macOS app. Quick unlock
gives the existing unlock step the vault's password from the Keychain, after
Touch ID, instead of from the keyboard. Everything else about unlocking and
locking stays as decided above.

### What is kept, and where

- **The vault's password itself**, exactly as the person typed it: the KDBX password or the `bw` master password. Not a key derived from it, which keepass-rs would have to accept and nobody has checked. A KDBX key file is still read from its path. A database that needs a hardware key (challenge-response) gets no quick unlock.
- **Never the `bw` session key.** With a copy of `bw`'s folder it opens the vault after a lock ([Vaultwarden](#vaultwarden)), so keeping it would make locking pointless. Quick unlock covers `bw unlock` only. When `bw` needs `login`, for example with two-step login or after a logout, the person types the password.
- **One Keychain item for each vault**, separate from local state, which holds no secret values. It is found by the vault's local mapping (the KDBX file, or the `bw` server and account), never by an alias from shared data, so a pull cannot choose which item is read. Remapping the alias deletes the item.
- **Who reads it:** only the shell, after a person's click on **Unlock with Touch ID**. The shell passes the password to the core as it passes a typed one, as a delivery for that vault's unlock target. The helper path does not change, and **the core still holds no vault password after unlocking.** A reconnect, a background read, a connector or Claude never starts quick unlock, and Leyline never shows the Touch ID prompt by itself.
- **The item's attributes:** the data protection keychain (`kSecUseDataProtectionKeychain`), `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`, `kSecAttrSynchronizable` false, and an access control of **`.biometryCurrentSet` only**, with no `.devicePasscode`, `.userPresence` or `.companion`.
- **Why `.biometryCurrentSet`:** Apple says the item "is invalidated if fingers are added or removed", while with `.biometryAny` it "is still accessible ... if fingers are added or removed". With `.biometryAny` or a password fallback, anyone who knows the Mac's login password could add their own finger, or type that password, and get the vault password. After a change of fingers the item no longer works: Leyline deletes it, says why, turns quick unlock off for that vault and asks for the password. After that unlock it offers to turn it on again, with the fingers enrolled then.

### When the password is required

- **The first unlock after each start of the app.** At start, Leyline deletes any quick unlock items left behind, for example by a crash. An item is therefore written only after a typed unlock in the same run, and lives until the app quits. This keeps the glossary's rule that quick unlock never skips the password the first time.
- **24 hours after the last typed unlock** of that vault, fixed, not a setting. No limit on the number of quick unlocks: it adds nothing to the time limit.
- **When the stored password is rejected**, for example because the KDBX password or key changed, a reloaded file has another key, or the `bw` master password changed: one attempt, then Leyline deletes the item and asks for the password. It never tries the stored password again.
- **When Touch ID is not available now**, such as a Mac without it or a closed lid without a Touch ID keyboard: the password field is shown, and the item stays.
- KDBX and `bw` follow the same rules. The only difference is `login`, above.

### After each kind of lock

The lock rules above stay: screen lock, logout and sleep always lock, and the
idle time is 1 to 240 minutes, 15 by default.

| Lock | Next unlock |
|---|---|
| Idle time, a person's **Lock**, screen lock, sleep | Quick unlock is offered, within the 24 hours |
| Logout, quitting the app, a crash | The password: the app starts again and deletes the items |
| Fingers changed | The password: the item is deleted |

### Turning it on and off

- **Off by default**, for each vault, as a local setting on this computer, never in shared data.
- **On:** the person turns it on for one vault, sees which threats it adds (below), and confirms with Touch ID. The item is written at that vault's next typed unlock, because the core keeps no password after unlocking and never asks a helper for one.
- **Off:** turning it off, removing the vault, or remapping its alias deletes the item.
- **Another Mac or a restored backup:** the item never syncs and never migrates. Apple says such items "never migrate to a new device", and that "disabling the device passcode" deletes them, but what that means on a Mac is not tested. Since items also die with the app, a restore never brings back a working quick unlock.

### Threats

What it adds:

- **Someone at the person's awake, logged-in Mac with an enrolled finger**, or at a locked Mac that itself unlocks with Touch ID, can unlock every vault that has quick unlock on, within its 24 hours. This includes another person whose finger is enrolled on a shared Mac, and the person's own finger under pressure. Turning it on says so.
- **A second copy of the vault password**, in the Keychain, while the app runs. The system Keychain and Touch ID protect it, not Leyline.
- **Malware in the person's session** can ask for the item. The system shows a Touch ID prompt each time, but the person may approve one that looks like Leyline's. It can also attach to the app process until a signed release uses the hardened runtime, as for any typed password.

What it does not change: same-user malware stays out of scope
([threat model](../threat-model.md)). The secret still goes only to its bound
target. Claude gets no tool that unlocks, reads or turns on anything. Locking
still ends each helper. None of this is a guarantee.

### Not checked yet

Apple's pages, read on 2026-12-03 in their JSON form, for
[`SecAccessControlCreateFlags`](https://developer.apple.com/documentation/security/secaccesscontrolcreateflags)
and its `biometryCurrentSet` and `biometryAny` (macOS 10.13.4 and later),
[`kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`](https://developer.apple.com/documentation/security/ksecattraccessiblewhenpasscodesetthisdeviceonly),
[`kSecAttrSynchronizable`](https://developer.apple.com/documentation/security/ksecattrsynchronizable),
which cannot be combined with `ThisDeviceOnly`, and
[`kSecUseDataProtectionKeychain`](https://developer.apple.com/documentation/security/ksecusedataprotectionkeychain),
which Apple recommends for every keychain operation on macOS, do **not** say:

- **whether such an item needs a signed app with a keychain access group.** Answered on 2026-12-04: yes. Apple's [TN3137](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains) says biometric protection needs the data protection keychain, whose access groups come from entitlements that "must be authorized by a provisioning profile". The app is signed with `com.apple.application-identifier` from a profile when the person gives one. Without it quick unlock is off ([signing](../../platform/macos/docs/signing.md#quick-unlock-and-the-provisioning-profile)). Developer ID releases have no profile yet.
- whether the macOS prompt offers the login password as a fallback for `.biometryCurrentSet` alone.
- a closed lid with and without a Touch ID keyboard, and a Time Machine restore.

### Decided on 2026-12-04 by the maintainer

- **Fingers changed between runs.** Items die with the app, so each run writes a new one, bound to the fingers enrolled then. Invalidation alone missed a finger added between runs. Turning quick unlock on therefore records the biometry state hash next to the item, as a record that holds no secret, outlives the app and is never in a workspace. Before a later run writes the item, Leyline compares it. If it changed or is missing, no item is written: Leyline says that the enrolled fingers changed since quick unlock was turned on, turns it off for that vault and offers to turn it on again, as after a change within a run.
- **The hash** is `LAContext.domainState.biometry.stateHash` (macOS 15 and later), which Apple says "will change" when fingers are added or removed (read on 2026-12-04). `evaluatedPolicyDomainState` is deprecated since macOS 15 and is not used.

### The automatic lock setting

The idle time and quick unlock live in the app's **Settings** window (the App
menu, ⌘,), in a vaults pane, as local settings, with the glossary's terms. Proposed texts:
a group **Automatic lock** / *Automatyczna blokada* with **Lock vaults after [15]
minutes without use** / *Blokuj sejfy po [15] min bez użycia*, and a note saying that
screen lock, logout and sleep always lock. Also proposed: a group **Quick unlock** /
*Szybkie odblokowanie* with, for each vault, **Unlock with Touch ID** /
*Odblokowuj za pomocą Touch ID*, shown only when the Mac has Touch ID. The HIG advises against an app's own biometric opt-in (local copy,
release 2026-09-27, *Managing accounts*). This one is needed because it stores a
vault password, a trade-off the person chooses for each vault. The screens are
designed in the task that builds them.

### Linux

Quick unlock with fprintd and Secret Service stays a direction, after macOS. It
needs its own check of what can bind a Secret Service item to a fingerprint.

## Consequences

A shared account does not show in the device's log who used it. Personal keys
can, if the device records which key was used. Leyline's local log does not
replace the device's log. When someone leaves a team, shared passwords must be
changed, and that person's keys and accounts removed from the devices.

Accepted on 2026-12-02. Prototype 5 chose how to read KDBX, showed that `bw`
is isolated on macOS, and tested the choice of logins in a model and against
an SSH server. Prototype 4 tested web logins. The core must pass the same tests
of logins when it gets secrets. **The `sudo` shortcut stays off until it passes
its own test,** which needs a terminal in a shell. The `bw` tests must pass on
Linux before a release for Linux.
Kerberos and SSH certificates are tested separately. Until one passes on a
platform, it stays off there and does not hold back the rest.

Leyline, the helper and the program that receives a secret hold it in memory.
Same-user malware is out of scope ([threat model](../threat-model.md)).
