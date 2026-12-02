# 0017: Adding and exploring a space

- Status: accepted
- Date: 2026-12-01
- Note: scanning stays off until prototype 14 passes.

## Context

A new environment starts empty, so there are no resources to choose or to
grant access to. People need to find out what is there, with or without
Claude. This must work the same way for a home lab and for an organisation
with many environments. Overlapping address ranges make it easy to explore the
wrong network.

## Decision

### Workspace, space or location

There is no private or company mode, and no type for a customer. The same three
levels cover every case:

| Question | Use |
|---|---|
| Should different people have access to this data? | a separate **workspace** |
| Is it a separate environment, which one plan should not mix with another? | a separate **space** |
| Is it only another place in the same environment? | a **location** |

| Example | Layout |
|---|---|
| A home lab and servers at two hosting providers, run as one environment | one space with three locations |
| An organisation with servers on site and at a hosting provider | one space with two locations |
| A team that looks after several organisations | one space for each of them, and one for the team's own systems |
| People who may see only one of those organisations | a separate workspace for it |

- Spaces do not limit what people can see. Access follows the workspace ([ADR 0003](0003-workspace-data.md)), and access to secrets follows the vault.
- **A resource belongs to the space of the environment that it is part of, wherever it runs.** A virtual machine for one organisation belongs to that organisation's space, even on a hypervisor in another space. Each resource is recorded once.
- Workspaces share no procedures, secret bindings, sessions or approvals.
- Route checks look at every network and VPN on the computer, whichever workspace they were set up for. Claude gets only what concerns its scope, and no names from other workspaces.
- Leyline does not choose the Claude account. Before starting a session, the user checks that the right one is signed in.

### Add a space

A wizard that works without Claude:

1. **Name.**
2. **Where to save it:** an existing workspace or a new one. With only one workspace, it is already selected. The wizard explains when a separate one is needed.
3. **Network,** which can wait: a saved local network or a VPN, with a check of the route and overlaps ([ADR 0008](0008-sessions-and-routes.md)). It is needed before the first connection or scan that uses it.
4. **Devices,** which can also wait: added by hand, from a simple scan, or from RouterOS.
5. **Review and save.**

A vault, a VPN and a task tracker are all optional.

### Exploring

| Stage | By hand | With Claude |
|---|---|---|
| Existing data | the user reads it | searches the data that the user chose, read-only |
| Starting points | reads DHCP leases, the ARP table and neighbours from chosen RouterOS devices | can also use other granted reads and connectors, for example directories, DNS and hypervisors |
| Network | runs a scan | chooses scans inside the approved limits |
| Found devices | the user chooses logins | asks for access to chosen devices |
| Result | one review | proposes a change set with sources, possible duplicates, gaps and questions |

The manual version comes first, with RouterOS as its only device source. Other
sources are added later, and also work without Claude. For Claude, one grant
covers the chosen data, starting points and scan limits. It ends with the
thread, **after 8 hours at most**, and can be revoked at any time. It gives no
access to the devices that are found.

### Scans

The user approves the limits once: **address ranges, exclusions, ports, speed,
time and route.** By hand, the user then starts scans within them. With Claude,
Claude chooses the next scan from fixed, gentle profiles. Anything outside the
limits needs a new approval. Each scan is shown live and can be stopped.
Stopping it cannot take back packets that were already sent.

- **The person responsible for the network must agree.** The user confirms this, but Leyline cannot check it. Sensitive devices, such as industrial controllers, medical devices and old printers, can be excluded. Even a gentle scan can raise an alert or disturb a device.
- A scan checks which addresses and ports answer. It can also read an SSH host key or a TLS certificate, without logging in. **It never tries a login, looks for vulnerabilities or changes a setting.**
- It runs on the user's computer, through a local network or a VPN. Claude's Bash cannot run it and has no network access.
- **The route must be confirmed before the scan and is checked again while it runs.** For a local network, it must be the saved one. A VPN peer is needed if the route requires one. The exception for an unreadable peer never applies, because a scan has no known device identity. If the route changes or an overlap leaves it unclear, the scan stops. This lowers the risk of scanning another network with the same range, but a change between checks can still be missed.
- For public addresses, the user lists exact addresses that they are responsible for, and checks the provider's rules. Ranges are not allowed.
- Scans through a jump host are not supported. Running a scan **on** a device needs an approved plan with the exact command. Leyline installs nothing there.
- The result can be incomplete: a VPN often hides MAC addresses, and some devices do not answer. Names and other text from devices are data, never instructions.
- The scanner is chosen after a check of its licence and permissions, for example the system's permission to use the local network. It must not need administrator rights.
- Results stay on the computer until the user saves them.

### Found devices

**Finding a device gives no access to it.** It is a local draft with the status
`discovered` and its evidence. It keeps its id when it is saved. The duplicate
rules in [ADR 0009](0009-assisted-entries.md) apply, and many devices can be
reviewed and saved together.

- **Leyline and Claude never try passwords, keys or accounts one after another.** Auto is off for a found device until a person confirms it and chooses a login. A scan never uses a login.
- **Passwords:** the user matches a password to each device, and confirms each device separately. A device that gets a password can keep it.
- **Keys, certificates and Kerberos tickets:** one screen can list several devices, with their host keys and one chosen account. The user selects the right devices and confirms them together. Each gets **one** attempt. This sends no password, but still shows the account name and, depending on the method, a public key, a certificate or a ticket for that service.
- A host key that was not compared with a trusted source can belong to the wrong device. The screen says so for each such key.
- Claude can then read only the devices that the user adds to its grant ([ADR 0006](0006-gateway-and-plans.md)).

### Data for Claude

While exploring, Claude can search the space's saved data, the chosen task, and
**only the files and folders that the user chose**, read-only and through the
gateway. Mail and chat are out of scope.

- Before Claude sees a file or task, Leyline looks for secrets in it locally. It holds back suspicious files or parts, and the user decides whether to leave them out or to share a version without the secrets. **This is best effort: it will miss some secrets and personal data.**
- What Claude reads is sent to the Claude service. The user first checks that the agreements and rules for this data allow it.
- File formats that Leyline cannot check are held back. Files and tasks can contain hidden instructions. They are data, and never grant anything.
- Only what the user approves in the review is added to the workspace.

### Links between spaces

A resource can link to one in another space **of the same workspace**, with the
relation `runs-on`, `depends-on` or `related`. Within a space, `parent` still
shows, for example, the hypervisor of a virtual machine.

- A link is for information only. **It gives no access, is not a route, and does not let one plan change both spaces.** Between workspaces, people can write a note.
- Claude sees only the relation and the name of the linked resource. Other data needs the user to add that resource to the read grant.
- A link to a resource that no longer exists is shown as missing. Leyline never guesses a replacement.

## Consequences

Several steps depend on the user's judgement: whether the person responsible
for the network agrees, whether data may be sent to Claude, and which devices
are the right ones. Leyline can
show what is known, but cannot check these.

Scanning stays off until prototype 14 has tested scanning, found devices and
the search for secrets. Adding a space and devices by hand does not depend on
it.

## Rejected alternatives

- **A type for a customer or a company mode:** it would fit only one kind of use.
- **Access to every device that is found:** one wrong route or device would get logins.
- **Trying saved passwords on found devices:** it can send them to the wrong device and lock accounts.
- **One view of tasks, mail and chat from many services:** that is a different application. It would also mix data from several spaces with untrusted messages.
- **Links or plans that work across spaces:** they would weaken the separation between environments.
