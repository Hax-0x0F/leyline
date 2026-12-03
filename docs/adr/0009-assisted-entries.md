# 0009: Claude proposes entries, Leyline saves them

- Status: proposed
- Date: 2026-12-01
- Note: changes to facts that Leyline reads are also reviewed. [ADR 0016](0016-current-state-and-history.md) (accepted) has no exception.

## Context

During work people find things that nobody recorded, for example a forgotten
host. Today a person adds it by hand to the inventory and again to the vault.
Claude should prepare all of it, with one review and **without seeing the
password**.

Requirements:

- Adding Vaultwarden items by hand must keep working, next to adding them from Leyline.
- KeePassXC databases can be generated or edited by hand. Leyline must read both, and add entries to the second kind.

## Decision

### Vaults stay usable by hand

Leyline is never the only way to change a vault. It keeps no copy of vault
contents as a source of truth, and needs no special naming or fields on items
that people create. An item added, renamed or edited by hand keeps working,
because references use ids. A new item is linked through **Link an existing
item**. A deleted item is reported as missing.

### Change sets

Claude gets `find_matches`, `propose_changes` and `get_change_status`. A
change set covers **one space** and can:

- add or update resources, access entries, networks, notes and procedures,
- request a new vault item, or a link to an existing one,
- update the name, username or URLs of a vault item that is already linked.

The core allocates ids, validates the set and shows **one review screen built
from the stored set**: a readable file diff, the vault, collection and item
name, and where each secret comes from. The user can edit the set or reject
parts of it. The core checks that the remaining parts are still consistent.
Approval follows the rules for plans ([ADR 0006](0006-gateway-and-plans.md)):
a digest, a short expiry, single use and a recheck. Any edit needs approval of
the edited version. Claude cannot approve or apply a change set, and **a
delegation never covers one**.

Claude **cannot write workspace files directly** ([ADR 0005](0005-claude-code-sessions.md)).
Saving a change set does not commit or push, so the user still decides when
others get it. Deleting or retiring an entry is proposed separately.
Leyline never deletes vault items.

### Found hosts

1. Claude collects evidence with granted reads, for example the DHCP leases and ARP table of a router. Active scans are not inventory reads. They follow the limits in [ADR 0017](0017-adding-and-exploring-spaces.md).
2. `find_matches` compares the MAC address, serial number, name and address **within the space**. An address alone never proves that two entries are the same device, and randomised MAC addresses are weak evidence. Uncertain matches go to the user, never into an automatic merge.
3. A new resource gets the status `discovered`, with the date, source and finding of each piece of evidence. Claude leaves unknown fields empty and does not guess them.
4. A person confirms it and sets `active` and `verified`. **An unverified entry never receives a secret automatically.** Connecting still needs the route, identity and binding checks.

### Where a new secret comes from

Claude chooses none of the values. The user picks one option in the native UI:

| Option | What happens |
|---|---|
| **Type it** | A secure native field passes the value straight to the vault helper |
| **Generate it** | The vault helper generates it. This only stores a value; setting it on the device needs an approved plan, never a delegation |
| **Link an existing item** | The user picks an item; Claude gets only a confirmation, not the list of items |
| **Later** | The entry is saved without a secret, and Leyline lists it as missing |

A password typed into the Claude conversation is already in its transcript,
and Leyline cannot take it back. The app tells users to use the native field,
and to change a password that was pasted into the conversation.

### Vaultwarden

- The helper sends the item to `bw create item` through **stdin**; local help (2026.11.1, checked 2026-12-01) documents this. The value is never an argument or a file. How an item is put in an organisation collection still needs a test.
- Each space maps its vault collection and item name template **in local settings**. Pulled data cannot choose where a secret is stored. The user's vault permissions still apply.
- The helper syncs before it reads or creates an item, so it sees changes made by hand. Before creating an item, it looks for likely duplicates and shows them to the user only.

### KeePassXC

Each database alias has a local mode:

- **`read-only`** (default). Generated databases always use it.
- **`add-only`**, for a database people edit by hand. Leyline can add entries with the method chosen below, but not change or delete existing ones. KeePassXC, a sync tool and Leyline may all use the file. The next rules apply to methods that write a database directly. Each write needs a backup, a check for changes since the file was read, and an atomic replacement. If the file changed, Leyline reloads it and checks for duplicates again, and any change to the set needs a new review. The check and the replacement are not one atomic step, so prototype 8 must show that no change is lost.

Adding entries is required, so a failed method is replaced, not dropped. Prototype 8
tests these in order, and the first one that passes is used:

1. **KeeShare in Import mode.** Leyline writes a small share file that nothing else writes, and KeePassXC imports it into a chosen group. **Leyline never writes the main database**, and KeePassXC never writes the share file. The user sets up the group and the share password once.
2. `keepassxc-cli merge` of a small database on a private copy, followed by a full comparison and an atomic exchange of the files. It is considered only if KeeShare fails its tests, and it must pass all of its own. Choosing it also needs a change to ADR 0004, which rules out merging.
3. A **separate database that only Leyline writes**, which KeePassXC may open through `AutoOpen`.
4. The user adds the entry in KeePassXC and links it. This is the last resort.

Until a method passes, Leyline only reads KeePassXC databases, and offers **no
interim feature for adding entries**. Users can still add entries in
KeePassXC and link them.

The [KeeShare documentation](https://raw.githubusercontent.com/keepassxreboot/keepassxc/develop/docs/topics/KeeShare.adoc)
(a summary was read on 2026-12-01) describes Import as read-only. KeePassXC
watches the file and merges changes by time, and older data moves to the entry
history, which must be enabled. Signing is deprecated, so Leyline cannot rely
on it. An import can also **change existing entries**. The share file therefore
contains only entries that Leyline created, never reuses another entry's UUID,
and is protected like a vault. An entry counts as saved only once Leyline can
read it in the main database by its UUID. Until then, it is shown as pending,
and Leyline does not use its secret. Synchronize mode is never used.

KeePassXC can save a database in three ways. **Use alternative saving method**
turns on one of the last two
([documentation](https://github.com/keepassxreboot/keepassxc/blob/2.8.0/docs/topics/DatabaseOperations.adoc)
and [source](https://github.com/keepassxreboot/keepassxc/blob/2.8.0/src/core/Database.cpp)
of 2.8.0, read on 2026-12-01):

| Mode | What it does |
|---|---|
| Safe save (default) | writes a new file next to the old one, then replaces it atomically |
| Temporary file | writes to the temporary folder, removes the old file, then moves the new one into place. For a moment, the file can be missing |
| Direct write | empties the file and writes it again. Others can read an incomplete file, and an interruption can damage it |

The setting only changes how KeePassXC writes the file. It adds no entries,
and does not make it safe for two programs to save the file at once. Before a
save, KeePassXC normally compares a hash of the start of the file, but the
check and the save are not one atomic step. **Each method is tested with all
three modes.** Leyline never reads or changes the user's setting. If a method
is safe only in some modes, it stays off until this ADR says how Leyline can
handle the others.

The first automated tests of direct writing
([results](../../prototypes/05-kdbx/README.md), reviewed and repeated on
2026-12-01, on macOS only) found no safe method. Replacing the file can lose a
change made at the same time, and even its backup may not contain that change.
`keepassxc-cli add` showed the title, username and URL in its arguments and
changed other data. `keepassxc-cli merge` was the best candidate for direct
writing, but did not pass every test.

Shipping any of these methods needs this ADR to be updated and accepted.

`keepassxc-cli add` (2.8.0) can prompt for or generate a password. Its help
does not show how to get the new entry's UUID. It also takes the entry path,
username and URL as arguments, so these are visible to other local processes.

When a database is generated, its source owns it. Leyline saves the resource
without the secret and creates a **task for the owning system**: the suggested
entry, without a value, and a link to the procedure. A person, or the user's
normal Claude Code in that repository, makes the change there. After a
rebuild, the user links the new entry.

Resources with a `source` work the same way: Leyline drafts a change for the
owning inventory and never edits the generated file. Adapters that write to
such systems need their own ADR.

### Saving in order

A vault and a workspace cannot be changed in one transaction:

1. Recheck the digest, the files and the matches. Record the operation locally, **without secret values**. If this fails, stop.
2. Create the vault item with a random operation id, and record its UUID.
3. Write the files atomically with the new reference.
4. Show the result. The first use still needs a binding ([ADR 0004](0004-secrets.md)).

If step 2 has an uncertain result, Leyline syncs, looks for the operation id,
and **never creates a second item automatically**. One match is shown to the
user to link; none or several mean the user decides. If step 3 fails, Leyline
keeps the item's UUID, and only the file step can be repeated, after a new
review if the files changed. Leyline shows an unused item but never deletes it.

## Consequences

- One review replaces typing the same data twice.
- A change set can be partly done. The UI shows each step.
- Changing a password on a device and in the vault is a separate feature in phase 6.

## Rejected alternatives

- **Claude edits the files and runs `bw`:** it would hold the secret, and skip the review.
- **Saving without review:** a wrong match or name would spread to everyone who shares the workspace.
- **Putting the password in the tool call:** it would be in the conversation.

## What acceptance waits for

- **Prototypes that gate acceptance:** [prototype 8](../prototypes/6-to-11.md#8-assisted-entries-gates-saving-vault-items) gates saving vault items. It tests Vaultwarden items, and the KeePassXC methods in the order above until one passes, each with all three save modes. The ADR says that shipping any of these methods needs this ADR to be updated and accepted. The first KDBX tests ([prototype 5](../prototypes.md#5-secrets-equal-priority-keepassxc-and-bw), macOS only) found no safe method for direct writing. How an item is put in an organisation collection still needs a test.
- **Parts that stay off until their own tests pass:** saving vault items waits for prototype 8. Until a KeePassXC method passes, Leyline only reads KeePassXC databases and has no interim feature for adding entries.
- **Questions for a maintainer:** if KeeShare fails and `keepassxc-cli merge` is the method that passes, does [ADR 0004](0004-secrets.md) change to allow merging? ADR 0004 rules it out, so choosing it needs that change. Only a maintainer can make it, and only if that case arises.
- **Other ADRs:** it depends on [ADR 0006](0006-gateway-and-plans.md) (proposed) for the approval rules that change sets follow, and on [ADR 0005](0005-claude-code-sessions.md) (proposed) for the rule that Claude cannot write workspace files directly.
- **Ready now?** No. It waits for prototype 8.
