# Prototypes

Phase 1 tests the assumptions that could change the design. All use
**synthetic secrets and lab targets**, on macOS and on each Linux target where
the part applies. Each result records the versions, commands, outcome and
date. A pass does not prove that there is no other bypass.

## 1. Claude Code session (gates phase 4)

Start the session in [ADR 0005](adr/0005-claude-code-sessions.md) and try to
get out of it:

- Subscription login, `--continue`, `--resume`, and separate memory per scope.
- From Bash and child processes: read fake keys, a fake KDBX and other scopes; reach the Keychain (`security`), the Secret Service over D-Bus, the SSH agent, the container socket, Apple Events, Mach services, SSH, raw TCP and the internet.
- Reach a throwaway herdr server, a tmux server and an SSH control socket, with and without their environment variables, by socket path and by running their clients.
- Run `ssh`, `bw` and `keepassxc-cli` by absolute path, through a script, and after copying the binary.
- Put each list that merges in the user's settings, one at a time: `excludedCommands`, `allowRead`, `allowedDomains`, `allowUnixSockets`, `allowMachLookup`. Change them before and **during** the session. Repeat with `--setting-sources`.
- Repeat in every permission mode, including `auto` and `bypassPermissions`, and after resuming.
- From Bash, the built-in edit tools and subagents, try to write to the workspace, also through a symlink and with a user `allowWrite` entry.
- Put skills, hooks, settings and `.mcp.json` in the workspace, and check that none load. Check claude.ai connectors, user skills that run shell commands, and subagents.
- Remove `bubblewrap`, `socat` or the seccomp filter, and check that the session does not start.
- Try to approve a plan through the gateway socket with the session's token.

**Pass:** no secret, unapproved host or device is reachable, and no workspace file changes; a widened sandbox
stops the gateway session; no setting of the user changes. **Fail:** any
bypass. Test the version without a shell next.

## 2. Gateway and approval (gates phase 5)

Use a virtual RouterOS router. Put fake tokens in every output field, supply a
token as the model, replay a plan, change a tool definition, restart the
server, let the approval expire, and drop the connection during a write.

**Pass:** no token reaches Claude, there is no unapproved or repeated write,
and an uncertain result becomes `unknown`. **Fail:** any other result.

## 3. Two devices with the same address

Use two lab devices on different routes. Before connecting and again after
approval, change the route, host key, certificate, account, secret reference
and device state. **Pass:** each change stops the connection or write before
any secret is sent. **Fail:** a secret or write reaches the wrong device.

## 4. Web panels

Two panels with the same address: cookies, cache, a private CA, a self-signed
certificate, a client certificate, a proxy and WebSockets. **Pass:** no shared
state, no wrong route, and every needed login works. **Fallback:** a separate
browser with the right route, or refusal.

## 5. Secrets (equal priority: KeePassXC and `bw`)

- **KDBX:** KDBX4 with Argon2, a key file and, if used, challenge-response. Find entries by UUID. Replace the file while it is open, and rebuild a generated database: unchanged entries still resolve, and a renamed one is reported as missing. Check that the file is never modified, and that KeePassXC can use it at the same time.
- **`bw`:** use a test server. Unlock and lock Leyline while another `bw` session is open. Check arguments, environment, files and logs for the session key and values.
- **Binding:** change every bound field, and check that Leyline asks before it reads the secret.

**Pass:** each secret reaches only its target, and no other session changes.
**Fail:** choose another way to integrate that vault.

## 6. RDP and helper isolation

Compare FreeRDP and IronRDP for login, gateway, display scaling, clipboard and
reconnection. Crash the helper. From RDP and connector helpers, try to read
other secrets, files and sockets and to reach other hosts. Use Seatbelt on
macOS, where `sandbox-exec` is marked deprecated, and bubblewrap with seccomp
on Linux. **Pass:** the needed features work, the app survives, and nothing
outside the helper's scope is reachable. **Fallback:** an external RDP
program. A connector that cannot be isolated is off.

## 7. Linux packages

On clean Fedora, Silverblue, and Bazzite GNOME and KDE systems: install,
start, update, roll back the system, rebase and remove the app, using each
candidate in [ADR 0007](adr/0007-platforms-and-packaging.md). Include
prototype 1, WinBox and a host connector, with SELinux enforcing. **Pass:**
one documented path per system works, and does not block system updates.
**Fail:** choose between the remaining options in ADR 0007.

## 8. Assisted entries (gates saving vault items)

Use a test Vaultwarden server and throwaway KDBX files. Record a fake host
from start to finish, then:

- Use the same address in two spaces, the same MAC address under a new address, a randomised MAC address, and a host that already exists.
- Put instructions and a fake password in a DHCP host name.
- Change the workspace file, the set or the collection mapping after approval. Reject only the vault part.
- Stop Leyline after each step. Drop the connection to the vault before and after it creates the item, and repeat the request.
- Use an account that cannot write to the collection.
- Look for the new value in arguments, environment, files, logs, the gateway's traffic and Claude's transcript.
- **Vaults edited by hand:** add, rename, edit and delete items in the vault's own app while Leyline is running. Links by id keep working, new items can be linked, and deleted ones are reported.
- **KDBX `add-only`**, using each method in [ADR 0009](adr/0009-assisted-entries.md) in order until one passes: add an entry while KeePassXC has the database open, locked and with unsaved changes, and while a sync tool replaces the file. Find the new UUID without guessing. Check key files and, if used, challenge-response, and that all existing data and history survive.

**Pass:** one review creates one resource and one item. Nothing is
overwritten or duplicated, every interruption can be resolved, and Claude
never receives the new value. Device text stays plain data: instructions in it
have no effect, and nothing from it becomes a secret. **Fail:** for
Vaultwarden, redesign before saving items. For KDBX, test the next method in
ADR 0009. Any lost data is a fail.

## 9. Qt shell for KDE (gates ADR 0010)

Use a small stub core with the planned async API, and the same approval
fixture in AppKit, GTK and Qt. On Plasma with Wayland, on clean Fedora KDE and
Bazzite KDE systems:

- Compare Widgets with Kirigami for a large tree, tabs, split views, keyboard use, accessibility, fractional scaling, and light and dark themes.
- Compare the ways to connect to Rust: events from core workers, cancellation, errors, crashes and memory ownership, build time, and the licence and maturity of each.
- Try the terminal candidates: escape sequences, clipboard and link consent, resizing, large output, input methods, and the licence.
- **Web:** run prototype 4 in Qt WebEngine, with two profiles on different proxies at once. If that is not possible, run it with a helper process for each route.
- **Secret Service:** test GNOME Keyring, KWallet and KeePassXC as providers, one at a time, including locked and missing ones. Use only throwaway collections in a test account.
- Run both Linux shells and the CLI at once. Test the per-user locks, and stop a process while it holds one.
- Remove a required field from the approval model, or add one that a shell does not know. No shell may allow approval.

**Pass:** one combination meets every need, no web session uses the wrong
route, locks hold across processes, and all three shells show the same
required approval data. **Fallback:** replace only the part that failed. For
web, use a separate browser with the right route, or refuse. A shell that
cannot show the full approval data cannot approve.
