# Core: logins, vault helpers and secrets in memory

Part of [Leyline core](../README.md).

## Logins

`LoginChooser` decides which login a connection uses
([ADR 0004](../../docs/adr/0004-secrets.md#choosing-a-login-auto-picker-manual)).
It reads nothing and starts nothing: it sees shared data through a
`ResolvedResource`, the person's choices through `LocalState`, and vaults and
the agent through `VaultView` and `AgentView`, which give only whether an
item exists, is locked, deleted or ambiguous, its user name, and whether a
key is in the agent. `next(&local, &Request, &vaults, &agent)` returns one
`Next`:

| Step | When |
|---|---|
| `Confirm { login, binding, account }` | the exact use is not bound yet: one screen and one click confirm the binding and the first use on this target |
| `ConfirmEmergency { login, screen, binding }` | a person picked emergency access: the screen shows the target with its port, the account and the entry, and on the first use the binding, which the same click confirms |
| `Unlock { vault }` | the vault of the login is locked |
| `Picker { reason, prefill_user }` | nothing can be used, and why (`PickerReason`) |
| `TypePassword { user, connection }` | the person types a password for this connection |
| `Refused(RefusedReason)` | nothing is sent |
| `Ready(ReadyAttempt)` | one attempt with one user name and one method |

**Callers.** A `Request` names its `Caller`: a person (`Connect`, `TryAgain`
or `Pick(Picked)`), an approved plan, a reconnect, a background read, a
connector, delegated work or a read grant. Only a person confirms, unlocks,
picks or types: every other caller gets `Refused(NeedsPerson(step))` where a
person would be asked, so it can use only a login that a person already bound
for this exact target, and never a local default. A login from the picker
exists only inside `PersonAction::Pick`. `ApprovedPlan` can be made only by
the core's own approval record, which comes with plans (phase 5). Until then
no plan can be built outside the core's tests.

**Rules, in the order they apply:**

0. A `sudo` purpose is refused for every caller: the shortcut stays off, and no `sudo` password is sent before prototype 2 passes ([ADR 0006](../../docs/adr/0006-gateway-and-plans.md)).
1. `mcp` entries have no login. A web entry is refused for every caller but a person (`WebOnlyForAPerson`): Claude cannot fill in or submit a web login ([ADR 0004](../../docs/adr/0004-secrets.md#web-logins)). SFTP runs over SSH and follows exactly SSH's rules (since the macOS shell's SFTP uses them, 2026-12-03): its own binding, a password only after a confirmed host key, and the person's local defaults. Telnet never gets a login (`PlainTextTypedOnly`): it is plain text, and the person types it at the device. VNC never gets one (`OpensOutsideLeyline`): it opens in the system's viewer, and Leyline sends nothing.
1a. A person's `LogInAs` (**Log in as…**) opens the picker (`PersonAsked`) for any entry with a login, also a stopped or an emergency one, and reads nothing. What the person then picks goes through the rules below.
2. An entry stopped after a rejected login opens the picker for a person's `Connect` and is refused for every other caller. `TryAgain` and `Pick` are new attempts, and the stop is cleared when one works.
3. An entry marked emergency, in shared data or remembered on this computer, is refused unless a person picked the login (or an approved plan showed the account), before any vault is asked.
4. Auto takes the first that exists, and never the next one: the choice remembered for this entry, the suggestion in shared data, and for SSH (and SFTP) and a person only, their default for the resource, else for the space. A suggestion from a level that cannot be read (`Resolved::Unknown`) opens the picker.
5. A suggestion is mapped to one login and never combined: a personal slot, or the resource's own login for it, which replaces the whole slot there (the method named in shared data, else the slot's preference for this resource, then its preferred method, its key, its password). There, a method the slot lacks opens the picker. A shared login with a key (the key, and a `secret` is kept for `sudo` and not read). A shared login with only a user name opens the picker with the name filled in. A shared secret uses the item's user name if shared data has none, and opens the picker if they differ. User names are compared exactly, with case.
6. A former emergency login that waits to be chosen again opens the picker.
7. A method that is off on this platform opens the picker. `MethodsOn::default()` is a password and a key. Certificates and Kerberos stay off until their tests pass.
7a. A web or RDP entry takes only a password: a key, certificate or ticket opens the picker (`PasswordOnly`), before any binding is asked for. On those entries a slot gives its password, whatever it prefers for SSH, when shared data names no method ([ADR 0028](../../docs/adr/0028-slots-on-web-and-rdp.md), proposed).
8. `WinBox` never gets a password, however it was chosen.
8a. An SSH (or SFTP) password, from a vault or typed, is refused (`HostKeyNotConfirmed`) unless the target's identity is a confirmed SSH host key. Nothing is read (decided on 2026-12-02). A key, certificate or ticket sends no password, so its own rules apply.
8b. A web password, from a vault or typed, is refused (`WebIdentityNotConfirmed`) unless the target's identity is a TLS key (`TlsSpki`) that the shell confirmed in this flow: a certificate that the system trusts, or a key that the person confirmed. The binding then names the origin: the protocol, address, port and key, which only HTTPS has. Plain HTTP reports no identity and is refused: ADR 0004 allows a password there only after route and peer checks, which are not built yet. Nothing is read.
8c. An RDP password, from a vault or typed, is refused (`RdpIdentityNotConfirmed`) unless the target's identity is a TLS key (`TlsSpki`) that the shell confirmed for this connection: the key the person confirmed on first use. The binding names it (ADR 0004 binds a secret to the target's identity). The shell's session checks in every attempt that the server presents that key before the password goes ([FFI: `hand_rdp_password`](../crates/leyline-ffi/README.md#logins)). Nothing is read.
9. Emergency access is refused here for every caller but a person's pick or a plan that shows the account. A person's pick that is not confirmed yet gets `ConfirmEmergency` as the last step before the attempt, after rule 10. On the first use that step carries the unbound binding of rule 11, so one screen and one click confirm both (issue #5). The shell's `confirm_emergency_connection` saves the binding and returns the next step with the confirmation, which holds for that call only. Anything that needs the person before it, such as unlocking a vault, comes first, and the screen is never shown twice. A login that is a remembered emergency account on this resource (same user name, and the same item, key, certificate or ticket, or the same slot) is emergency access on any entry. **A vault entry chosen in the picker that is the secret of an emergency account on the same resource** (`EmergencyRecord::names_item`, the same KDBX entry or Vaultwarden item whatever its field) is emergency access too. The picker lists it apart, so it never becomes an ordinary login there, is never remembered and is recorded as an emergency use. On another resource the same entry is an ordinary login, since ADR 0004 recognises an account on its resource only. A key is not treated so, since one key often serves many accounts.
10. A key must be in the agent, else the picker. The login's password is never tried instead. A vault item is checked again. A typed password must be there for this connection and account. A vault item chosen in the picker, or a remembered choice of one without a slot, is used only with the item's own user name. Another name opens the picker (`ItemUserDiffers`), and an item without one too (`NoUserName`), so a person who wants another name uses manual entry (decided on 2026-12-02).
11. A use that is not bound asks (`Confirm`), or, for emergency access, inside `ConfirmEmergency` (rule 9). A typed password is not bound. A key typed by hand is bound like any key.
12. Reconnecting never goes through a jump host: added with routes.
13. Otherwise `Ready`.

Every `Request` carries an `Observed` for its workspace and location
([Emergency memory](#emergency-memory)). Without one that covers the place,
the step is `Refused(NotObserved)`.

**Results.** `record` (or, with feature `vault`, `record_delivery` and
`record_without_value`) takes the server's answer, and returns an
`EmergencyUse` when emergency access worked: access entry, account, address,
port and method, for the local log and the reminder that rules may require
changing the password. `Rejected` and `Unknown`
stop the entry for every caller, and the stop is kept in local state.
`Accepted` clears it, and remembers a picked login for this entry only if the
person asked and it is not emergency access.

**Permits** (feature `vault`). `issue(attempt)` turns a ready
attempt into a single-use `leyline_sealed::Permit` for its target: the
binding's digest and the generation of the load it was chosen in (`Binding::target_id`), so a
`sudo` use and a login never share a target, and a reload that starts a new
generation makes older permits useless (see *A reload that changes nothing*
below). `read(vault, local, permit, ticket, generation)` is the only way the
core reads a vault value: it refuses and withdraws a permit of another
ticket, an older generation, or a binding no longer confirmed, then calls
`Vault::read`, which consumes the permit and returns a `Delivery` for that
target. A typed password is kept as `Sealed` for its connection and account
only, and `typed_delivery` seals it under its permit once and takes it out. Like `read`, it and `typed_copy` send nothing for a ticket of another generation: the permit is withdrawn with `Stale`, and the password stays for its connection. `read_again` reads a ticket's vault value again under a new permit, with every check of `read`, for an RDP session's reconnection. The earlier receipt is settled only when the vault gives the value, so the result is recorded once. **An RDP session keeps its typed password** (decided by the user on 2026-12-09, as the Windows client does): `typed_copy` seals a copy under the first permit and keeps the password for that connection and account. `typed_again` seals another copy for each reconnection under a new permit. It applies the checks of `read_again` that fit a typed password: this ticket's delivered receipt and the same generation. Each copy is `leyline_sealed::Delivery::seal_copy`, so it exists only inside its delivery. The FFI keeps it only for an attempt whose session matched the confirmed TLS key (rule 8c): another key clears it, and so does the end of the attempt. `disconnect`,
`lock_all` and `expire` clear typed passwords: `expire` after the automatic
lock time, the same 1 to 240 minute setting as the vaults (`set_typed_idle`),
counted from the password's last use, which is each time the chooser finds
it for an attempt or delivers a copy of it. `typed_passwords()` gives a handle that clears them from
another thread while the chooser is busy, so a lock never waits for a login
being chosen. Clearing memory is best effort.

**Untrusted text.** User names on confirmation screens come as
`MetadataText`: cut to 256 characters, and flagged when they hold control,
invisible or direction-changing characters. The binding keeps the exact
name.

**Feature `vault`.** Everything that can reach a value (`Vault`, permits,
deliveries, typed passwords) compiles only with it. It is on by default. A
crate that serves Claude depends on `leyline-core` without it.

## Vault helpers

`VaultHelpers` (feature `vault`) is the core's `Vault` and `VaultView` over
the vault helpers ([leyline-vault-helper](../crates/leyline-vault-helper/README.md),
decided on 2026-12-02):

- **One helper per unlocked vault.** The caller starts it with `leyline_helpers::start_vault_helper` and hands the channel to `unlock_kdbx` or `unlock_vaultwarden`, with the password as a delivery for the channel. It goes into the helper once, and the core keeps nothing of it. The helper keeps the opened database or `bw` session key.
- **Metadata only:** `state` and `search` ask the helper. Values come only from `Vault::read`, sealed under the permit. A vault that this computer does not map is `NotMapped`. A locked one is `Locked`. A helper that breaks the protocol is dropped, and its vault is locked.
- **Mapped vaults** are given when the helpers are made, and again with `set_known` after a person changes a mapping, and a vault no longer mapped is `NotMapped`. The caller locks a vault whose mapping changed, so no helper keeps the old database or account.
- **Locking** ends the helper, and its memory goes with it: `lock`, `lock_all` (a person, screen lock, logout, sleep), and `expire(now)` after the idle time without a vault read. The idle time is `AutoLockIdle`, a local app setting of 1 to 240 minutes (15 by default, never shared data). `from_minutes` refuses other values, and `set_idle` changes it. Screen lock, logout and sleep always lock. `expire` also locks a vault whose helper sent something nobody asked for.
- **Locking wins at once.** `VaultHelpers` is shared between threads. The map of open helpers is behind a lock held only for a moment, never across a request, and each helper's channel has its own lock. Locking takes helpers out of the map and kills them with their `Stopper`, so a search, read or unlock in progress ends at once. An unlock in progress returns `UnlockError::Cancelled` and installs nothing, and a value read after the lock is dropped. The caller takes an `UnlockStart` (`unlock_start(now)`) before it starts the helper and gives it to the unlock, so a lock of every vault that comes while the helper starts, before the unlock is recorded, also cancels it: the helper gets no password. A lock of one vault, which an unlock does first, does not count. A `bw` helper that is not busy runs `bw lock` first, on its own thread, within 10 seconds, but for Leyline the vault is locked at once. `lock`, `lock_all` and `expire` never wait for a helper.
- **Quick unlock** supplies the same password delivery from the macOS shell's Keychain item ([ADR 0004](../../docs/adr/0004-secrets.md#decided-on-2026-12-03-quick-unlock-on-macos)). `quick_unlock_vaultwarden` is `unlock_vaultwarden` without `bw login`: when `bw` is logged out it sends nothing and returns `UnlockError::NeedsLogin`, so a stored password never logs in.
- `&VaultHelpers` is also a `Vault` and a `VaultView`, so a caller that shares the helpers (the FFI keeps them in an `Arc`) reads through `LoginChooser::read` without exclusive access.

## Handing a password to OpenSSH

A vault password, or one the person typed in Leyline, reaches `ssh` by
[prototype 5](../../prototypes/05-logins/README.md)'s method: `SSH_ASKPASS`
with `SSH_ASKPASS_REQUIRE=force`, and an askpass helper that fetches the
value once over a private unix socket. It is never an argument or an
environment value, and the shell never sees it. ADR 0001 keeps program
starts out of the core, and the ADRs do not say where the socket and helper
live, so **the smallest design was chosen (2026-12-03, for the maintainer to
confirm):**

- **The socket and its sink** are in `leyline-helpers` (`askpass::AskpassHandoff`), next to the vault helpers' channel. It makes a folder of mode 0700 in the temporary folder it is given, a socket of mode 0600 in it, and waits on a thread (two minutes) for one connection. That connection gets the delivery through a `TargetSink` for the attempt's target (`AttemptTicket::target`), then the socket is removed, so a second ask finds nothing. A value with a line break or a zero byte is refused, because the askpass protocol would cut it. Without a connection, `finish` cancels the delivery (`NotSent`). The peer is not checked: the folder's mode keeps other users out, and same-user malware is out of scope.
- **The helper program** is its own crate, [`leyline-askpass`](../crates/leyline-askpass/README.md): no dependency on the workspace code or `leyline-sealed`, core dumps off, and it prints the value or nothing.
- **The shell starts `ssh`** (ADR 0001) with `SSH_ASKPASS`, `SSH_ASKPASS_REQUIRE=force` and `LEYLINE_ASKPASS_SOCKET`. The FFI's `hand_password` reads the value and returns only the socket's path ([FFI: Logins](../crates/leyline-ffi/README.md#logins)).
- **A password the program never asked for** (it ended first, for example on a host key it refused) left nothing, so nothing is recorded and the entry is not stopped. A key login that did not finish is recorded as `Unknown`, as the core says, because a key may have been offered.

Tests (`tests/vault_helpers.rs`, with a thread as the helper): unlock sends the password once and keeps the helper. Metadata as often as needed. One read through a permit. Locking ends the helper. A wrong password. The idle lock. The idle time only from 1 to 240 minutes, changed while unlocked. An unknown vault and a locked one. A broken helper locks its vault. Locking during a search that never ends, and during an unlock that never ends (the unlock is `Cancelled` and installs nothing). A lock of every vault, also the idle lock, after the unlock's start but before it is recorded, which cancels it before any password is sent. A helper that writes frames nobody asked for is locked by `expire`. A vault whose mapping went is `NotMapped`. A quick unlock of a logged-in `bw` that only unlocks, and of a logged-out one that sends nothing (a thread plays `bw`'s helper).

## Emergency memory

**The mark only adds limits** ([ADR 0004](../../docs/adr/0004-secrets.md#emergency-access)).
`open_for_logins(store, &workspace, &place, generation)` loads the person's
local state, adds every access entry marked `emergency` and the accounts its
login uses, **saves it**, and only then returns the `Observed` that
`LoginChooser::next` needs. A shell calls it when it opens a workspace, and
`LoginChooser::reload_workspace` after each reload, which observes the new
load the same way. No other code makes an `Observed`, so no login is chosen
from a workspace whose marks were not remembered. A state that cannot be
read or saved gives an `OpenError`, and nothing is chosen.

**A reload that changes nothing** (issue #79). Every write in the app and
every pull reads the workspace again. `reload_workspace(store, opened,
before, after, next_generation)` keeps the generation only when both loads
give the choice of logins the same values, and a new one otherwise. It
compares:

- every resource that resolves, with its id, name, file, space and location,
  and each access entry's protocol, emergency mark, host, port, route,
  suggested login, URL, connector and expected host key or TLS key, after
  inheritance.
- every route and network object and `leyline.yml`, as parsed, and any
  object file whose kind cannot be read.
- the emergency marks of local state after the new load was observed, so a
  mark that only the new load adds, or an account that a slot mapped since
  then gives, is a change.

Where a value is written (file, JSON Pointer, line) is left out, so a fact
or a note added elsewhere keeps the generation. Procedures, events and notes
are left out: no login reads them. When the generation stays, an attempt
chosen before goes on: an RDP reconnection, or a web fill a person deferred.
It was chosen from values the new load would give it too. Any difference,
also on another resource, starts a new generation, and the attempt sends
nothing (`Stale`). Local state that changes without a reload, such as a
binding or a slot, is checked at each read as before. Tests:
`tests/logins_reload.rs`.

- **Accounts** are recognised on their resource by user name and the vault item, key, certificate or ticket, and for a personal login also by its slot (decided on 2026-12-02: either keeps the limits). A shared login without a user name is recognised by its item. A typed password has no reference, so the same account typed by hand is not recognised (ADR 0004 names this limit).
- **Shared data cannot remove a mark.** If the mark goes, the entry is renamed or removed, or its login moves to another entry, `EmergencyMemory::pending_removals` lists the remembered entry and every limit stays. `confirm_removed` is called after a person confirms: the mark goes, and each account on that resource that no entry still marks waits until a person chooses it again (`PickerReason::ChooseAgain`). A resource that cannot be read is not listed, so its limits stay.
- A computer that never saw the mark cannot be protected by it.

## Secrets in memory

`leyline-sealed` is a separate, small crate that depends only on `zeroize`
([its README](../crates/leyline-sealed/README.md)). A password, token,
passphrase or session key exists in Rust only as its `Sealed` type, and
leaves only once, to the target it was approved for
([ADR 0004](../../docs/adr/0004-secrets.md)). The choice of logins uses it
behind feature `vault` ([Logins](#logins)), and
[`leyline-vault`](../crates/leyline-vault/README.md) seals values read from KDBX
databases and from `bw` with it. `scripts/check_boundaries.py` fails if a
crate that serves Claude depends on any of these crates or turns on
`leyline-core`'s `vault` feature. Every workspace crate says whether it
serves Claude (`[package.metadata.leyline] serves-claude`). A crate that does
not say fails the check, and so does a workspace where no crate serves
Claude. The `leyline` CLI serves Claude, because Claude can run it through
Bash, so it uses `leyline-core` without `vault` (decided on 2026-12-02). The
workspace's `leyline-core` dependency has no default features, and the FFI asks
for `vault`. A build of the whole workspace unifies features, so a release
of the CLI or another crate that serves Claude is built with `-p` alone. It is a crate of its own, not a module of
`leyline-core`, so that vault helpers can use it without linking the
workspace code, and so that a crate that serves Claude can be refused any
path to a secret by its dependencies alone.
