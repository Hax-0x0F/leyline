# Glossary: data

Part of [Glossary](../glossary.md).

## Data

### Workspace

- **PL:** Obszar roboczy (in use)
- **Is:** one shared set of data, kept as a git repository, a folder or a `.leyline` file. Access to the data follows access to the workspace.
- **Is not:** a space, an account or a project. Leyline itself is not a workspace, and this repo never holds one.
- **ADR:** [0003](../adr/0003-workspace-data.md), [0015](../adr/0015-single-file-workspace.md), [0017](../adr/0017-adding-and-exploring-spaces.md#workspace-space-or-location)

### Space

- **PL:** Przestrzeń (in use)
- **Is:** a separate environment in a workspace, such as a lab, a site or an organisation, which one plan never mixes with another.
- **Is not:** a permission boundary (access follows the workspace) or a customer type.
- **ADR:** [0002](../adr/0002-product-scope.md), [0017](../adr/0017-adding-and-exploring-spaces.md#workspace-space-or-location)

### Location

- **PL:** Lokalizacja (in use)
- **Is:** another place in the same environment, inside a space. Optional.
- **Is not:** a space, and not proof of where the computer is.
- **ADR:** [0017](../adr/0017-adding-and-exploring-spaces.md#workspace-space-or-location)

### Network

- **PL:** Sieć (decided)
- **Is:** an address range recorded in a space. The same range can exist in several spaces.
- **Is not:** a saved local network, which is local state, or a VPN.
- **ADR:** [data model](../data-model.md)

### Saved local network

- **PL:** Zapisana sieć lokalna (decided)
- **Is:** a local network that the user named and confirmed once. Leyline recognises it by several features together. It stays on the computer.
- **Is not:** proof of which network or device it is. All of its features can be forged.
- **ADR:** [0008](../adr/0008-sessions-and-routes.md#network-context)

### Route

- **PL:** Trasa (in use)
- **Is:** how targets are reached: `direct`, `jump`, `external` or `any`. Leyline checks it before every connection.
- **Is not:** proof of which device answers. A route describes a path and cannot start one.
- **ADR:** [0008](../adr/0008-sessions-and-routes.md#route-checks)

### Peer

- **PL:** Peer (in use)
- **Is:** the VPN peer that carries traffic to a target, identified by its public key. A route can require an expected peer.
- **Is not:** the target device, or a peer's display name.
- **ADR:** [0008](../adr/0008-sessions-and-routes.md#route-checks)

### Jump host

- **PL:** Jump host (decided)
- **Is:** a fallback route through another SSH host, chosen and confirmed by a person for each connection.
- **Is not:** the normal route, an emergency account, or access to the jump host itself.
- **ADR:** [0008](../adr/0008-sessions-and-routes.md#jump-hosts)

### Resource

- **PL:** Zasób (in use)
- **Is:** a device or a service, identified by its id and reached through its access entries.
- **Is not:** an address. The same address can belong to different resources.
- **ADR:** [0008](../adr/0008-sessions-and-routes.md#sessions), [data model](../data-model.md)

### Colour

- **PL:** undecided. Candidates: *Kolor*. Until it is decided, the PL interface uses the EN term.
- **Is:** an optional field of a space, location or resource, one of seven names, shown as the tint of its symbol in the sidebar and a bar on its tabs. A resource without one takes its location's, then its space's.
- **Is not:** a meaning, a status or a permission. Leyline gives no colour a meaning.
- **ADR:** [0033](../adr/0033-main-window-layout-and-look.md#4-the-sidebar-shows-kind-colour-and-reachability)

### Parent resource

- **PL:** Nadrzędny zasób (in use). The form's field is *Nadrzędny*.
- **Is:** the resource in the same space that a resource's `parent` names, such as the hypervisor of a virtual machine. The sidebar shows the resource under it.
- **Is not:** a location, or a link to a resource in another space.
- **ADR:** [data model](../data-model.md#rules)

### Child resource

- **PL:** Podrzędny zasób (decided), plural *Podrzędne zasoby*
- **Is:** a resource whose `parent` names another resource of its space. The parent's page lists its child resources.
- **Is not:** a resource at a location, or one that links to it from another space.
- **ADR:** [data model](../data-model.md#rules)

### Access entry

- **PL:** Dostęp (decided), plural *Dostępy*
- **Is:** one way to reach a resource: `web`, `ssh`, `sftp`, `rdp`, `winbox`, `telnet`, `vnc` or `mcp`, with its port, route, login and expected identity.
- **Is not:** a login or a session. The mock-up's EN label "Accesses" differs from the docs' "access entries".
- **ADR:** [0004](../adr/0004-secrets.md), [data model](../data-model.md#rules)

### Login

- **PL:** Logowanie (decided)
- **Is:** one account and one method of logging in: a password, an SSH key, an SSH certificate or a Kerberos ticket. It is used as a whole.
- **Is not:** an account, a user name or a secret. Parts of two logins are never combined.
- **ADR:** [0004](../adr/0004-secrets.md#accounts-and-logins)

### Account

- **PL:** Konto (in use)
- **Is:** a user on a target, personal or shared.
- **Is not:** a login, which adds the method, or the Claude account a session uses.
- **ADR:** [0004](../adr/0004-secrets.md#accounts-and-logins)

### Picker

- **PL:** Wybierz logowanie… (decided), as the command that opens it
- **Is:** the native search of vaults, keys, certificates and tickets in which a person chooses a login. **Log in as…** opens it.
- **Is not:** something Claude can see or use.
- **ADR:** [0004](../adr/0004-secrets.md#choosing-a-login-auto-picker-manual)

### Fill here

- **PL:** Wypełnij tutaj (decided)
- **Is:** the command in the Session menu and a web page's context menu that fills a login into the field a person clicked in, when Leyline cannot find the login fields by itself.
- **Is not:** submitting the form, or filling a field in a frame from another origin.
- **ADR:** [0004](../adr/0004-secrets.md#web-logins)

### Slot

- **PL:** Miejsce logowania (decided)
- **Is:** a name in shared data for a personal login or key, such as `admin`. Each person maps it locally to their own user name and methods, or to a key or certificate in the agent.
- **Is not:** a secret, a vault item or an account. Shared data never says what a slot points to.
- **Avoid (pl):** slot, sloty, slotu, slotów, slotem, slocie, slotom, slotami, slotach
- **ADR:** [0004](../adr/0004-secrets.md#references)

### Separate login

- **PL:** Logowanie odrębne (decided)
- **Is:** a person's own login for one slot on one resource, which replaces the whole slot there: its user name, methods and preferred method. It is local, like the slot.
- **Is not:** a remembered choice for one access entry, a default for a resource, or a preferred method for a resource. Parts of it and of the slot are never combined.
- **ADR:** [0004](../adr/0004-secrets.md#accounts-and-logins) ("it can differ for one resource")

### Auto

- **PL:** Automatycznie (decided)
- **Is:** choosing a login without asking: the remembered choice, else the suggestion in shared data, else for SSH the person's local default. It uses the first that exists, and stops if that one cannot be used.
- **Is not:** trying another login, method or account after a failure, or emergency access.
- **ADR:** [0004](../adr/0004-secrets.md#choosing-a-login-auto-picker-manual)

### Manual entry

- **PL:** Wpisz ręcznie (decided)
- **Is:** a person typing a user name, then a password or choosing a key, certificate or ticket, for one connection. A typed password stays in memory only and is never saved.
- **Is not:** a vault item, or a remembered choice.
- **ADR:** [0004](../adr/0004-secrets.md#choosing-a-login-auto-picker-manual)

### Remembered choice

- **PL:** Zapamiętany wybór (decided)
- **Is:** a login a person chose in the picker and asked to remember for one access entry, kept on this computer. Auto uses it first while its binding is unchanged.
- **Is not:** shared data, a suggestion for other entries, or emergency access, which is never remembered.
- **ADR:** [0004](../adr/0004-secrets.md#choosing-a-login-auto-picker-manual)

### Stopped entry

- **PL:** Wstrzymany dostęp (decided)
- **Is:** an access entry after the target rejected a login. Nothing tries it again by itself, also after a restart, until a person connects or tries again.
- **Is not:** a disabled or deleted entry, or a locked account on the target.
- **ADR:** [0004](../adr/0004-secrets.md#decided-on-2026-12-02-not-built-yet)

### Binding

- **PL:** Powiązanie (decided). Related resources are *Związane zasoby* in the interface, so that they do not mix with *Powiązanie*.
- **Is:** the local record that ties a secret, key, certificate or ticket to its exact use: workspace, resource, access, address, route, peer, account, identity and purpose. Any change asks again.
- **Is not:** shared data, a grant, or trust in an identity.
- **ADR:** [0004](../adr/0004-secrets.md#binding)

### Emergency access

- **PL:** Dostęp awaryjny (in use)
- **Is:** an access entry marked `emergency`. It is never used automatically, and a person confirms each new connection.
- **Is not:** a jump host or a fallback route. A grant or a delegation never selects it.
- **ADR:** [0004](../adr/0004-secrets.md#emergency-access)

### Vault

- **PL:** Sejf (in use)
- **Is:** KeePassXC, Vaultwarden or the system keychain, where secrets live. Shared data holds only references to them.
- **Is not:** the workspace. Leyline never keeps a copy of vault contents.
- **ADR:** [0004](../adr/0004-secrets.md), [0009](../adr/0009-assisted-entries.md)

### Secret reference

- **PL:** Odwołanie do sekretu (decided)
- **Is:** the id of a vault item or entry, a local slot or a key fingerprint, never the value.
- **Is not:** a secret. A missing secret is a missing reference, never a placeholder value.
- **ADR:** [0004](../adr/0004-secrets.md#references)

### Vault alias

- **PL:** Nazwa sejfu (decided)
- **Is:** a short name in shared data for a KeePassXC database or a Vaultwarden vault. Each person maps it locally to a file, or to a server and an account.
- **Is not:** a path, a server address or a secret. Shared data never holds those.
- **ADR:** [0004](../adr/0004-secrets.md#decided-on-2026-12-02-not-built-yet)

### Automatic lock

- **PL:** Automatyczna blokada (decided)
- **Is:** Leyline locking its vaults by itself: after a time without a vault read, when the screen locks or the person logs out, and when the computer sleeps. Open sessions continue.
- **Is not:** closing sessions, or locking the vault's own application.
- **ADR:** [0004](../adr/0004-secrets.md#decided-on-2026-12-02-not-built-yet)

### Quick unlock

- **PL:** Szybkie odblokowanie (decided)
- **Is:** unlocking a Leyline vault with Touch ID on macOS, with the vault's password kept in the Keychain behind biometrics, while the app runs and for 24 hours after it was last typed. Off by default, for each vault. A fingerprint on Linux is a direction that is not designed yet.
- **Is not:** a way to skip a vault's password the first time after the app starts, or a way for Claude to unlock anything.
- **ADR:** [0004](../adr/0004-secrets.md#decided-on-2026-12-03-quick-unlock-on-macos)

### Backup

- **PL:** undecided. Candidates: *Kopia zapasowa*, *Backup*. Until it is decided, the PL interface uses the EN term.
- **Is:** an earlier version of a `.leyline` file that Leyline keeps on this computer, outside the file's folder, before each save replaces the file. A local setting says how many are kept.
- **Is not:** a [conflict copy](working-on-connections.md#conflict-copy), a saved copy made with [Save a Copy](#save-a-copy), or a backup of a device's configuration.
- **ADR:** [0015](../adr/0015-single-file-workspace.md#saving)

### Save a Copy

- **PL:** undecided. Candidates: *Zapisz kopię*, *Zapisz jako kopię*. Until it is decided, the PL interface uses the EN term.
- **Is:** saving a change of a `.leyline` file as a new file, which the person names, while the opened file stays as it was. Leyline offers it when the volume cannot replace the file in one step, or after a [conflict](working-on-connections.md#conflict).
- **Is not:** a [backup](#backup), or a copy of a note inside the workspace.
- **ADR:** [0015](../adr/0015-single-file-workspace.md#saving)

### Synced folder

- **PL:** undecided. Candidates: *Folder synchronizowany*, *Synchronizowany folder*. Until it is decided, the PL interface uses the EN term.
- **Is:** a folder that a sync tool, such as iCloud Drive, Dropbox or Syncthing, copies between computers. Saving a `.leyline` file there is not tested, and Leyline says so once.
- **Is not:** a [network share](#network-share) or a git repository.
- **ADR:** [0015](../adr/0015-single-file-workspace.md)

### Network share

- **PL:** undecided. Candidates: *Udział sieciowy*, *Zasób sieciowy*. Until it is decided, the PL interface uses the EN term.
- **Is:** a folder on another computer that this one mounts, such as an SMB or NFS share. Saving a `.leyline` file there is not tested, and Leyline says so once.
- **Is not:** a [synced folder](#synced-folder), or a Leyline [network](#network).
- **ADR:** [0015](../adr/0015-single-file-workspace.md)

### Encrypted file

- **PL:** Zaszyfrowany plik (decided)
- **Is:** a `.leyline` file that the person chose to encrypt as a whole, opened by a passphrase or by one of its recipients' keys. Proposed, not built.
- **Is not:** an encrypted folder or git workspace, or protection of a workspace that is open.
- **ADR:** [0024](../adr/0024-encrypted-leyline-files.md)

### Passphrase

- **PL:** Hasło pliku (decided)
- **Is:** the secret that opens an encrypted file in passphrase mode. It lives in a vault or the keychain, never in shared data.
- **Is not:** a vault's password or a login's password.
- **ADR:** [0024](../adr/0024-encrypted-leyline-files.md#2-key-a-passphrase-or-recipients-chosen-for-each-file)

### Recipient

- **PL:** Odbiorca (decided)
- **Is:** a public key that an encrypted file is encrypted for. Whoever holds its private key can open the file.
- **Is not:** access control inside a team, or a person's account.
- **ADR:** [0024](../adr/0024-encrypted-leyline-files.md#2-key-a-passphrase-or-recipients-chosen-for-each-file)

### Recovery key

- **PL:** Klucz odzyskiwania (decided)
- **Is:** one more recipient of an encrypted file, whose private key the person keeps offline to open the file if their other keys are lost.
- **Is not:** a key that Leyline or anyone else holds for the person.
- **ADR:** [0024](../adr/0024-encrypted-leyline-files.md#3-recovery)

### Connector

- **PL:** Konektor (in use)
- **Is:** a separate program, run by Leyline, that gives Claude and the app tools for one kind of device or service. Shared data only names it.
- **Is not:** a claude.ai connector, which Leyline does not use, or code in a workspace.
- **ADR:** [0011](../adr/0011-connector-hub.md)
