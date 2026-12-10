# 0028: A slot gives its password on web and RDP entries

- Status: accepted
- Date: 2026-12-10

## Context

[ADR 0004](0004-secrets.md#accounts-and-logins) lets shared data name a
personal login by its slot, "and, for SSH, optionally a method". Without a
method, the slot's preferred method is used, and without one, its key, then
its password. The schema says the same: `method` is "the one way to log in
with SSH".

Web pages and RDP servers take only a user name and a password. Before this
change, a slot that preferred its key, or had a key and a password and no
preference, chose the key on a web or RDP entry too. On RDP the core then
asked a person to confirm a binding for the key, and only after that click
did the shell refuse, because RDP logs in with a password only. On the web
the picker opened with the reason that the method was not available in
this version, which was not the cause. Both were found while checking
slots for issue #76 on 2026-12-10.

## Decision

- On a web or RDP entry, a slot gives its password when shared data names
  no method, whatever the slot prefers. The password belongs to the same
  login as the slot's key, so nothing is combined.
- A slot without a password opens the picker there, with the reason that
  the login lacks the method the entry needs. Nothing is read or sent.
- Any login whose method is not a password, such as a method named in
  shared data or a remembered choice, opens the picker on a web or RDP
  entry before any binding is asked for (`PasswordOnly`), with the reason
  that the entry logs in with a password only.
- Everything else stays as ADR 0004 says: the first use on each target
  needs a person's confirmation, the binding names the slot's item, and a
  new mapping asks again.
- The first-use confirmation names the access entry's protocol, and for a
  web entry the address the password is filled in at, with its scheme,
  such as `https://srv-desk.example.com`. A person sees whether they
  confirm an SSH, web or RDP use of the slot's password.

## Consequences

- This widens where a slot's password can go. Before, a web or RDP entry
  that named a slot got its key and could not log in. Now a web or RDP
  entry in shared data that names a slot offers that slot's password to
  its host, and the person's confirmation of the first use on that target
  is the only check. Anyone who can change shared data can add such an
  entry. Leyline cannot tell an entry that belongs there from one that
  does not, so the person reads the protocol, the address and the target
  on the confirmation before they agree.
- One slot works for a person's SSH, web and RDP entries on the same
  account without a separate login per resource.
- A person who wants another account for RDP than for SSH uses a separate
  login for the resource, or the picker, as before.
- Revisit this if a web or RDP login method other than a password is
  added, for example Kerberos for RDP: the choice would then need the
  slot's preference again.
