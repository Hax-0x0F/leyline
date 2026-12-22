# User journeys

The paths a new person takes through the macOS app, from a fresh profile to the first useful result, then the main error paths. The `apple-ui-check` skill walks them at the end of each interface milestone, and a brief for interface work names the journeys it touches.

## How to walk them

- A Debug build, driven through the debug bridge ([debug-driving.md](../platform/macos/docs/debug-driving.md)), with synthetic data in a temporary folder. Never a real workspace.
- A fresh profile: export the Debug app's defaults domain, delete it before the walk and import it back afterwards. Local state (`--logins-state`) starts empty.
- The launch guard ([ADR 0027](adr/0027-approvals-in-herdr-gui-loops.md)) refuses a launch without `--open` or `--open-example`. "No workspace" is reached by opening the example and closing it. What a plain restart opens is not walked: only the stored list of open workspaces is read.
- Each journey runs in Polish with the light appearance and in English with the dark one. A snapshot at every step, named `<journey>-<step>-<lang>`.
- At each step: does the person know what they see, what to do next, and whether it worked? Findings are graded blocks, confuses or polish.

## Journeys

### 1. First workspace

1. First launch, no workspace: the welcome screen with Add Your First Device, Join a Team… and Recent.
2. Add Your First Device: a name, an address, how to connect. Nothing else is asked.
3. The device's details show in a new workspace in the Leyline folder, with Connect. The sidebar's line says that there is no author yet.
4. The next save asks for the author once. `git log` then holds the commit of the new workspace (`leyline.yml`, the space and the device) and that save.
5. File › New Workspace…: a name. More Options holds another place and a `.leyline` file.

### 2. Describe a site

1. A space and its SSH defaults, and two locations, each with a colour. Each opens its form at once, with the cursor in Name, and an empty name is refused at Save.
2. A device and a service, each with a description and a category. The service under the device as its parent, once by the form and once by a drag. Undo moves it back. The sidebar shows each with its symbol, in its colour or its location's, and the tab draws the colour as a bar.
3. Access entries on the device: SSH, a web panel, RDP, added in the form's sheet (Edit… or ⌘I). The resource's details show a Connect for each, and the space's page leads with a table of its resources.
4. Each save is one commit with a one-line message in the interface language, naming only the saved paths.

### 3. Notes and procedures

1. A note from the space's page with headings, a checklist, a link to the resource and a code block. A box ticked, saved. A note opened by a click replaces the preview tab, and typing or a double click keeps it.
2. A procedure from the resource's page (the "+" menu), its text and its details edited.
3. Rename a resource and move a note: each one commit, and links follow.

### 4. Connect

1. A click on a row selects it and connects nothing. Return, the details' prominent Connect, the toolbar's Connect, a double click (the last-used entry) and Connect With from the context menu connect.
2. SSH to a test server: the step in words with Cancel, the host key question, the login picker, a password, connected. The status line says the time, the address, the route and the encryption, and the overview table then shows the Last Connected time and connects from its button.
3. A tab restored at launch is not connected: it shows the name, the address, Connect and Close. After a failure it shows the error as text and Reconnect, and the line above says the state only.
4. Reachability: each row of the sidebar has a mark whose words are its VoiceOver label, the details and the table. Settings › Reachability turns the checks off, and every mark is then hollow with "Checks off".

### 5. Delete and undo

1. Delete a resource that is a parent, a location that resources use, a procedure, a note, then the whole space. Each confirmation says what goes and what changes.
2. Undo each, Redo one. Undo of a note's deletion does not bring it back, and its alert says so.

### 6. A second workspace

1. Join a Team…: clone the first workspace from a remote, into the Leyline folder.
2. Change the same thing on both copies, send one, then on the other use Sync › Send…, take the offered Get Changes, choose in the merge sheet, Finish and send.
3. A `.leyline` file workspace with one space, one resource and one note. Delete the resource, close and reopen the file.
4. Rename a workspace. Remove one with Forget on This Computer and one with Move to Trash.

## Error paths

| Path | What the person must see |
|---|---|
| SSH to a host that does not exist | Host not found, check the spelling, a VPN may be needed |
| SSH to a closed port | The device answered and refused; the port may be wrong or the service down |
| A wrong SSH password | The server refused the password; Leyline stopped after one attempt |
| A remote URL with a password in it | Refused, with the reason; the password is not shown or logged |
| A remote in the bracketed short form | Refused, with the forms that work |
| Opening a copy of a workspace that is already open | Refused; names the folder that is open; Show and Cancel |
| Remove a git workspace without a remote | Says this folder holds the only copy |

## Loops that cover them

`ui-workspace.sh` (journeys 1 and 6), `ui-objects.sh` and `ui-tree.sh` (2), `ui-notes.sh` and `ui-procedures.sh` (3), `ui-sidebar.sh`, `ui-ssh.sh` and `ui-ssh-login.sh` (4), `ui-look.sh` (the look of 2 and 4), `ui-delete.sh` (5), `ui-git.sh` (6: the Sync menu, sending and the merge sheet), `ui-leyline.sh` (`.leyline` files). The loops check each step on its own. Only a walk from a fresh profile shows the way between them.
