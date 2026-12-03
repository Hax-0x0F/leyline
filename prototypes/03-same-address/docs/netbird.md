# Prototype 3: NetBird

Part of [Prototype 3: design for two devices with the same address](../README.md).

## NetBird

### What an isolated test needs

| Part | Offline plan | Still to check |
|---|---|---|
| Management, signal, relay and STUN | the combined `netbird-server` runs all four | it starts and works without internet access |
| Identity provider | embedded Dex with local users. The setup API can create the first user and a token | its issuer address inside the guest |
| Database | SQLite, the default in the example configuration | the state is gone after a reset |
| TLS | a certificate from a throwaway private CA, in the guest only. Not `Let's Encrypt` | that every client accepts this CA |
| Clients | one each in `pc`, `gw-a1`, `gw-a2` and `gw-b1`, joined with throwaway setup keys. Each has its own state directory and daemon socket, and leaves DNS alone | that four daemons can share a guest without sharing state |
| Dashboard | not needed; use the API | that the API can do every setup step |

The quickstart needs a public domain, open ports and, by default,
`Let's Encrypt`. **Do not use it or its script.** Set `disableGeoliteUpdate` and
`disableAnonymousMetrics` to true. The first stops the GeoLite download, but
whether the server starts without that database is unverified. Other requests
must fail because there is no way out. Record them.

A separate guest namespace holds the server. Each client has its own link to
it, with no bridge between clients and no forwarding in the server's namespace.
Set `NB_FORCE_RELAY=true` in each daemon's environment, so all traffic uses
the local relay. This layout is **unverified**. It cannot show direct
connections, NAT traversal, or how NetBird chooses by latency between direct
connections.

### Size, versions and licences

| Item | Documented or published | Plan |
|---|---|---|
| Server | quickstart: a Linux VM with at least 1 CPU and 2 GB of memory | measure the server alone; the documentation read gives no figure for this smaller setup |
| Images, amd64, compressed | server 0.84.1: 99 MB; client 0.84.1: 23 MB | extract them into the guest image at build time, and measure the unpacked size |
| Version | 0.84.1, 2026-12-01 | pin each image by digest; tags can move |
| Licence | BSD-3-Clause, but AGPL-3.0 for `management/`, `signal/`, `relay/` and `combined/` | unmodified images, for local tests only. Review the terms before sharing a guest image. Not legal advice |

Today the lab's six containers can use 2.25 GiB in total. It refuses to start
with less than 5 GiB available, and has a 6 GB disk limit. With NetBird, the
two routers (1 GiB each), the guest and the namespace owner (2.5 GiB together)
could use 4.5 GiB.
That leaves too little of the current 5 GiB minimum, so this profile needs at
least 7 GiB. Whether the lab's host has that much is **unverified**.

**A full isolated test looks possible, but has not been shown to be practical
on this host.** If the probe cannot run offline or within these limits, stop.
Never use a NetBird account, a real network or a person's own client. The
**smaller test** would be a fake daemon API with synthetic replies. It can test
how Leyline handles replies, refusals, missing fields, changed peers and saved
selections. It **cannot show** NetBird's peer choice, routes, permissions,
crash recovery or real traffic.

### Several allowed peers

Offer lab-a's network through `gw-a1` and `gw-a2`. Use different metrics, then
equal ones, and stop the current gateway. NetBird's order is: connected before
idle, then the lower metric, then direct before relayed, then latency. From
0.82.0, the documentation also describes delays before some switches. A peer
can be in the expected set and still change between the check and the
connection. Remove one from the set, then make it the active one: Leyline must
refuse.

In the 0.84.1 source, a peer's `networks` list is filled in for the chosen
routing peer. **This is a candidate source, not proof.** Compare it with the
three observations used for WireGuard. Identify peers by public key, because a
display name does not identify a key.

### Switching

This is a separate, optional group. A failure here does not fail the route
checks. Only a throwaway daemon's selection is changed.

- `netbird networks select ID` **replaces** the selection by default. A narrow change needs `select --append ID` and `deselect ID`. Read the state again after each call, because the two calls are not one atomic change.
- By default, new networks are selected too. In the 0.84.1 source, an explicit selection, the default and "all off" are stored differently. The daemon's `Network` message has only a `selected` field for this, so **the list may not be enough to restore the earlier state exactly**. Test this with a network added during the work. If it cannot be restored, show the difference and ask. Never use `select all` to restore a partial selection.
- For a profile with an owner, detailed status and network selection need the *session holder* role or root. An administrator can also turn off network selection. Report a refusal, and never change profile ownership or service settings to get around it.
