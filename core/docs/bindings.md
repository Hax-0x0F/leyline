# Core: bindings

Part of [Leyline core](../README.md).

## Bindings

A `Binding` is one exact use of a secret, key, certificate or ticket
([ADR 0004](../../docs/adr/0004-secrets.md#binding)). The first use asks the
person, and **any change to any field asks again** before the secret is read
or the key used. Pulled data never renews one: a binding is built from what
Leyline is about to do and compared with the ones the person confirmed. This
slice only describes and compares bindings. When to build one and where
confirmed ones are kept come with the choice of logins and local state.

| Field | What it is |
|---|---|
| `workspace` | the workspace id, how it is kept (`folder`, `git`, `archive`) and where this computer opened it |
| `resource`, `access`, `protocol` | the resource, its access entry and protocol |
| `address`, `port` | where the connection goes after the route check; the port the program will use, never a default the core fills in |
| `route`, `peer` | the route id and the confirmed `WireGuard` or `NetBird` peer, if any |
| `identity` | the SSH host key or TLS SPKI hash that the person confirmed, or `not-verifiable` (plain HTTP, `WinBox`) |
| `account`, `method` | the user name and the one login method |
| `credential` | a vault item (`VaultItem`: a KeePassXC entry or Vaultwarden item with its field, never a `local` slot), a key fingerprint, a certificate identity (CA fingerprint, key id, principals, critical options, extensions) or a ticket (principal, cache, service) |
| `slot` | the local slot the credential was mapped from. What it points to is the credential, so a new mapping asks again |
| `purpose`, `emergency` | logging in or `sudo`, and the emergency mark |

- `Binding::changed_fields(&other)` lists the `BindingField`s that differ, so the question can say what changed.
- A `VaultItem` always writes out its field, with the provider's default, so `field: Password` and no field are the same item. A `local` slot is refused, also when local state is read.
- `Binding::digest()` is a SHA-256 over a canonical encoding: the bytes `leyline.binding/1` and a zero byte, then for each field in the order above its tag (0 to 16), the length of its bytes as 8 bytes big-endian, and the bytes. Text and lists are length-prefixed, an optional value starts with 0 or 1, and each kind of peer, identity and credential starts with its own tag, so text moved from one field to another never gives the same digest. The digest is not secret, and the choice of logins will derive the target of a permit from it ([`leyline-sealed`](../crates/leyline-sealed/README.md)).
- A new field of `Binding` does not compile until it is encoded and listed in `BindingField`.
