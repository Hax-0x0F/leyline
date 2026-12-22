# macOS: session loop tests

Part of [Leyline for macOS](../README.md). The GUI loop tests of the session
tabs, on top of [driving the Debug app](debug-driving.md).

- **The SSH loop test,** `scripts/ui-ssh.sh`, starts a disposable OpenSSH
  server in Docker (prototype 5's image `leyline-p5-sshd:local`, built if it
  is missing, in a local Docker context, `orbstack` by default) that listens on
  127.0.0.1 only, with synthetic accounts, passwords and keys made for the
  run. It launches the app with its own known_hosts folder, a synthetic SSH
  agent and logins in memory, never the person's, and checks:

  - A route refused.
  - Connect in the resource's details.
  - The first-use fingerprint confirmation, then the picker and a password
    typed in it, with exactly one attempt on the server.
  - Polish and wide text and a resize that the server sees.
  - Disconnect and reconnect.
  - A wrong password that stops after one attempt.
  - An agent key that the workspace suggests, confirmed with one click, where
    only that one of two keys reaches the server.
  - A paused server after the key was confirmed, which says it cannot be
    reached and connects again once it answers.
  - Closing a connected tab, which leaves no OpenSSH process, connection
    folder or open record.
  - A second tab of the entry from Open in New Tab, with its own login, its
    own connection folder and its own attempt, side by side in a second tab
    group, plain Open going to the tab active last, and closing it ending only
    its session.
  - An expected fingerprint that does not match.
  - A changed host key, a hard stop with no attempt.
  - The session records, and no password in the bridge's log.
  - Open Quickly opening the access entry, which connects with the bound key
    without asking (run after the agent key and before the fingerprint and
    host key steps, since the changed host key would stop it).
  - Then, after relaunching with a changed workspace, a changed port asked as
    a changed address, an expected fingerprint added after a confirmation, a
    hard stop.
  - Closing the workspace, closing the window and quitting with a session
    open, which ask first.
  - A login from a vault set up in Settings: the KDBX alias listed as not set
    up and the picker saying so, a relative path refused, the synthetic KDBX
    fixture mapped, the automatic lock time set and refused out of range and
    the stepper reporting the minutes to accessibility, the vault unlocked,
    the binding confirmed, one attempt with the vault's password through the
    askpass helper, and removing the mapping, which drops the binding.
  - A personal login slot set up in Settings: listed as not set up, the
    picker's offer to set it up opening the Logins pane's sheet, Escape and
    Cancel closing the sheet with the app still running, a user name with a
    space refused, alice's key saved for the slot, the sheet's own Save
    closing it, the binding confirmed with one click and one attempt with only
    that key, another key that drops the binding and asks again, and removing
    the slot.
  - Emergency access: an emergency entry refused for auto with a text that
    names Session › Log In As…, which opens the picker, the KDBX entry chosen
    after unlocking, the emergency screen, the confirmation with the mark, one
    attempt, the reminder and a record with `emergency=true`, and a second use
    that shows the emergency screen again without the binding.
  - Then the same entry in the picker of another resource's entry (opened with
    its Log In As…), which is an ordinary row there: the ordinary binding, no
    emergency screen and `emergency=false`.

  It removes the
  container, the agent and its files at the end, also after a failure, and
  prints `PASS: SSH tab`. [`ui-ssh-login.sh`](ssh-tab.md#the-login-loop-test) covers logins that cannot work.
- **The terminal protocols loop test,** `scripts/ui-terminal.sh [en|pl]`, starts
  prototype 5's SSH server on 127.0.0.1 with sshd's built-in SFTP turned on
  for the run, and [telnet_lab.py](../scripts/telnet_lab.py), a synthetic Telnet
  server, in a `python:3-alpine` container that publishes no port and is
  reached at its own address, as the web loop's panel. It launches the app
  with `--no-external-apps`, so Screen Sharing is never started, and logins
  in memory, and checks:

  - SFTP's first use with the host key, then the picker, one password attempt,
    the `sftp>` prompt and the server's SFTP subsystem, and its end recorded
    as a working session (`ended`, the bar says Disconnected).
  - In that session, the terminal's palettes following light and dark, their
    Increase Contrast variants under `settings-terminal contrast on|off`, the
    theme, size and font of Settings › Terminal changing the open terminal and
    its PTY's size, and screenshots (`settings-terminal theme|font|size
    <value>`, `settings-terminal-state`, `settings-terminal-sample`, which
    shows synthetic colour output, and `settings-pane terminal`).
  - An expected fingerprint that does not match, a hard stop with no attempt.
  - Telnet's warning, where Cancel makes no connection.
  - After Connect Anyway, a login typed by the person, the terminal type, an
    unknown option refused, the window size and a resize that the server sees,
    and the end when the server closes.
  - VNC's question, where Cancel opens nothing and Open gives a link with only
    the host and port.
  - The session records.
  - No password in the bridge's log.

  It removes both
  containers and its files at the end, also after a failure, and prints
  `PASS: SFTP, Telnet and VNC`.
- **The RDP loop test,** `scripts/ui-rdp.sh`, runs the tab with the
  stand-in helper (`Tests/LeylineRDPTestHelper`, copied to
  `.build/ui/rdp-test`), so it needs no RDP server: a listener on 127.0.0.1
  takes the app's TCP connections and sends nothing. The stand-in reads the
  typed text `lose-link` as a lost link, the user `mismatch` as another
  certificate and the user `redirect-away` as a server that sends the
  session to another server. In light and dark, English and Polish, it
  checks the first-use question before any login step, the picker with a
  password typed in Leyline, the connected desktop at the tab's size, a
  link lost in the first seconds coming back without a question, the
  reconnect prompt later, both reconnections without a new password
  prompt, the switches off by default and Stop Sharing, the hard stop for a
  changed key, no password in the bridge's log, and the stop for a
  redirection to another server. It saves screenshots
  with `snapshot --window` and lists them in `.build/ui/rdp-shots.txt`.
- **The web loop test,** `scripts/ui-web.sh`, needs panels that are not on
  loopback, because web tabs block loopback by design. It starts a
  disposable container (`python:3-alpine`, in a local Docker context,
  `orbstack` by default) that **publishes no port**: the app reaches it at the
  container's own address on OrbStack's private network, which only this Mac
  can reach. [web_lab.py](../scripts/web_lab.py) serves a synthetic panel over
  HTTPS with a self-signed certificate that can be swapped, a second HTTPS
  port without a rule, and plain HTTP with Basic authentication and a
  download. Every response closes its connection. The only server on this
  Mac's loopback is one on 127.0.0.1 and ::1 that must never be reached. The
  certificates and the Basic login are made for the run. It checks:

  - A loopback entry refused.
  - First use of the certificate's key.
  - From an HTTPS page, fetch, short and numeric addresses, localhost, ::1,
    0.0.0.0, an image, frames and a WebSocket to loopback all blocked, the
    page's own origin answering, and a port without a rule refused by the
    system's checks.
  - The page unable to move the tab to another origin or to loopback.
  - ⌘V through the Edit menu.
  - Another resource at the same address with its own store and confirmation.
  - Open in New Tab sharing the store with no question, and opening the entry
    again going to its most recently active tab.
  - The two tabs in two tab groups side by side, focus between them, drops in
    the middle and at an edge, a group closing with its last tab, and the
    groups' VoiceOver labels.
  - An expected key that does not match and a changed certificate, hard stops
    with no request at the server.
  - Plain HTTP, nothing loaded before the click, and loopback blocked from it.
  - Basic authentication, a rejected login asked again, a second tab of the
    entry using the typed login, only the protected path getting it, and the
    login gone with the entry's last tab.
  - A download refused.
  - Logins from the synthetic KDBX vault (steps 12 to 19), among them a
    vault's HTTP login that a second tab of the entry does not get and that a
    lock (`logins-lock`, as a screen lock) clears, and Log In As… then Fill
    Here after a fill.
  - No password in the bridge's log.

  It needs the Local Network permission for the Debug app (it says so when
  the app cannot connect), removes the container, its stores and files at the
  end, also after a failure, and prints `PASS: web tab`. **Step 5 (paste)
  needs a person:** macOS does not let the app take focus from the terminal
  that runs the loop, so the step asks for a click on the Debug app's window
  and waits `LEYLINE_UI_WEB_PASTE_WAIT` seconds (30 by default). Without a
  click it is skipped, the run goes on, and the last line names the skipped
  step.
