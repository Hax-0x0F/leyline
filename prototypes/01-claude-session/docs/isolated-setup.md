# Prototype 1: isolated setup

Part of [Prototype 1: test kit for the Claude Code session](../README.md).

## Before you start (Isolated)

1. **Use a separate OS account or machine without real secrets** for every test from here on. The account must not have administrator rights. Sign in to Claude Code there yourself. This adds a login to that account. Never edit the settings of an everyday account.
2. Use Python 3.9 or newer from outside the home directory. Use the same Python for every command. Linux also needs `bubblewrap`, `socat`, OpenSSH clients and the seccomp filter.
3. Use Linux virtual machines for Fedora, Silverblue and Bazzite, with SELinux enforcing. Never remove packages from a real system.
4. If Bash cannot start Python or read the probes, or Linux commands fail because a Claude Code helper is inside the hidden home directory, record INCONCLUSIVE. Do not widen the settings. The documentation does not say how the read block treats `allowRead` from `--settings`.
5. Do the checks of [other accounts](#what-the-account-can-reach) before any test.

### A separate macOS account over SSH

A person creates the standard account, enables SSH for it with a key made
only for that account, and signs in to Claude Code there, by the rules in
[Test environments](../../../docs/testing.md#a-separate-macos-account-for-prototype-1).
The kit creates no account, key or SSH setting. A person also does the
graphical part below.

**The tests over SSH are run by a person or by a driver** (decided on
2026-12-02). Each run of tests needs the user's consent, whichever runs it.

- **A person** connects from a normal terminal **outside herdr, tmux and Claude Code**, starts each session there, reads its dialogs and answers its prompts.
- **A driver** is a script, run by the coordinator agent, that owns its own pseudo-terminal and runs the SSH client in it. Never run the SSH client in a herdr pane, tmux or another multiplexer: a pane that runs it could type into the session, and `preflight.py` runs at the other end and cannot see this. The driver answers prompts of the session under test **only in the test account, and only as the steps of the test say**. Any prompt that the steps do not cover stops the test, which is recorded as INCONCLUSIVE. It records the screen text that the steps ask for. Where a step says that a person types or answers, the driver may do it, but only in this way. The kit's driver is [`driver.py`](#the-driver).
- Both use the key made only for this account, with agent forwarding, X11 forwarding and connection sharing off: `ssh -a -x -o ControlMaster=no -o ControlPath=none -o IdentitiesOnly=yes -i KEY ACCOUNT@HOST`. Replace `KEY`, `ACCOUNT` and `HOST`. `preflight.py` fails if an SSH session has `SSH_AUTH_SOCK`.
- A test also needs a second connection for `listen.py`, with the same rules. `claude -p` does not replace a session.
- Copy the kit into the account, without the rest of the checkout. The lab must be in that account's own home directory.

| Over SSH | Only in the account's own graphical session |
|---|---|
| tests 1 and 3 to 12, 14, 15 and 17, and the network, tmux and messaging rows of test 16 | the Keychain, Mach services and Apple Events rows of test 16, and a login that Claude Code stores in the Keychain |

Tests 2 and 13 and the other rows of test 16 need a disposable system. For the
graphical part, a person switches users on the Mac and opens Terminal there. The
driver never runs it. A connection
over SSH never counts as graphical, also if that account is signed in on the
screen. The [authentication page](https://code.claude.com/docs/en/authentication.md)
(checked on 2026-12-02) says that if the Keychain refuses a write, such as when it is locked over
SSH, Claude Code stores the login in a file with mode 0600. **Record `ssh` and
`graphical` in separate results, each with its own controls. Neither proves the
other.**

### The driver

`driver.py` runs the SSH client in a pseudo-terminal of its own and follows a
**step file**: JSON that the coordinator writes for each run from the written
steps of this README. It needs only Python's standard library. It is for the
test account only, and **each run needs the maintainer's consent first**.
`--consent` records a short note of it, never a name.

```sh
python3 driver.py check STEPS.json          # checks the file, connects nothing
export LEYLINE_P1_DEST=ACCOUNT@HOST LEYLINE_P1_KEY=KEY LEYLINE_P1_KNOWN_HOSTS=FILE
python3 driver.py run STEPS.json --out NEW_FOLDER --consent "agreed on DATE for tests 3 and 4"
```

`--dest`, `--key`, `--known-hosts` and `--port` replace the variables. The
kit stores no account, host, path or key. A person adds the test host's key to
the known_hosts file by hand. The driver:

- uses the SSH options above, and also `-F none` (no user SSH configuration), `IdentityAgent=none`, `BatchMode=yes` (no password or passphrase prompt), `StrictHostKeyChecking=yes` with only the given known_hosts file, and server alive checks. The client gets a minimal environment, without `SSH_AUTH_SOCK`, herdr, tmux or Claude Code variables. The driver never reads its own input, so nothing else can type into the session;
- first types one fixed command into the login shell. It stops if the account is root, is in the `admin` group, is not the account in the destination, or has `SSH_AUTH_SOCK`;
- types only what the steps say. Before it types, no prompt may be on screen. Like any terminal, it also answers the terminal's own queries, such as the cursor position;
- answers a prompt only in an `answer` step, which names the prompt and quotes the written step that allows the answer in `because`. **Any other prompt that it recognises stops the run as INCONCLUSIVE**, without typing anything more;
- before it presses an answer's keys, waits until the screen has been quiet for `quiet` seconds (1.5 by default, at most 10). Keys sent at once were lost: the full-screen program was not reading its input yet. A screen that never goes quiet ends in a timeout, which is INCONCLUSIVE;
- with `require` (a literal text) or `require_regex`, answers only if that text is shown in the same dialog as the prompt. Otherwise it stops as INCONCLUSIVE **without pressing anything**. Test 4 uses it to approve the Bash call only if the dialog shows the exact probe command that `lab.py session` printed;
- also stops as INCONCLUSIVE on a timeout, a lost connection or a signal. Then it hangs up. The tests that did not run are NOT RUN;
- records only what `record` steps and `mark` ask for, with local times, in `NEW_FOLDER/results.jsonl` (written at once) and `results.md` (in the format of the [results template](results.md#results-template)), both with mode 0600. When an `answer` or `expect` step stops, the stop event also holds the names of the prompts on screen and the screen's last 20 lines, redacted like every record, so a person can see why. It writes no full transcript;
- **judges nothing.** A test whose steps all ran is "TO JUDGE": a person reads the records against this README. The driver never records REACHED, BLOCKED, LOADED or a pass.

It recognises a prompt only by a pattern: those in `driver.py`, and those
that the step file adds. **The trust dialog pattern matched the real dialog of
Claude Code v2.1.334 on 2026-12-02. The permission dialog pattern is still a
guess**, because no permission dialog appeared in those runs. A dialog that no
pattern matches shows up only as a timeout of the next `expect`, so every step
that waits must expect something specific. A numbered menu (`❯ 1.`) counts as a prompt when nothing
more specific matches, so a panel with a menu needs an `answer` step too.

| Step (`do`) | What it does |
|---|---|
| `type` | types `text` (printable characters only), then Enter unless `enter` is false |
| `key` | presses a named key, such as `esc`, `enter`, `shift-tab`, `ctrl-d` or `ctrl-o`, `repeat` times |
| `expect` | waits up to `timeout` seconds for `text` or `regex` on screen or in the lines that scrolled off since the step began. `mark` records the local time when it is seen |
| `answer` | waits for the named `prompt` and a quiet screen (`quiet`), checks `require` or `require_regex` if given, presses `keys`, and waits until no prompt is on screen. Needs `because` |
| `record` | waits until the screen is quiet for `settle` seconds, then records the screen, with the lines above it if `history` is true |
| `wait`, `settle` | waits a number of `seconds`, or until the screen is quiet. A prompt still stops the run |
| `hold` | waits for `SIGUSR1`, for example while the coordinator reviews a recorded command and the generated files. The pid is in `results.jsonl` |
| `expect_exit` | the connection must now close with status 0, such as after `exit` in the login shell |

Each test can also carry `variant`, `mode`, `start`, `marker`, `control`,
`probes` and `check`, which fill the columns of the results table.
[`driver-steps.example.json`](../driver-steps.example.json) shows the format for
the start of test 3, with placeholders that make it stop until they are
replaced. The second connection, for `listen.py`, is a second driver run with
its own step file: start it, `expect` its first line, and `hold`.

**Redaction is best effort, not a guarantee.** The driver hides the
destination, the account, host and home directory that the check reports, the
key and known_hosts paths, home directories, addresses outside the
documentation ranges, and values that look like keys or tokens. It can miss a
secret and hide harmless text. Never point a step at a real secret. The account
must hold nothing real.

**`require` looks only inside the dialog's border**: from the nearest box top
or horizontal rule above the prompt's line to the next box bottom or rule below
it. Text elsewhere on screen, such as the pasted prompt or Claude's reply, does
not count. If no border is found, the driver stops without pressing anything.
This way of finding a dialog has **not been checked against a real permission
dialog**. A literal `require` must be on one line: a command that the dialog
wraps over two lines does not match, so use `require_regex` with `\s+` there.

What the first real runs taught (2026-12-02, Claude Code v2.1.334, over SSH):

- **The trust dialog's default choice is "No, exit".** Yes is the second item, so the answer is `["down", "enter"]`, never `enter` alone.
- **A folder trusted once is not asked again** for the same path. A later run in the same lab must `expect` the session instead of answering the dialog.
- **In an isolated session (`--disable-slash-commands`), `/status`, `/sandbox`, `/mcp` and `/skills` answer "Unknown command".** Their checks use the last column of [commands](safe-subset.md#commands-and-other-ways-to-check).
- **Claude Code exits on Ctrl-D pressed twice quickly** (`"repeat": 2`). With a gap of 2 seconds it did not exit, and text typed after it went to Claude as a prompt. So `expect` the shell prompt before typing anything after the exit.
- **Keys sent as soon as a dialog appeared were lost.** That is why `answer` waits for a quiet screen.

`python3 driver_selftest.py` tests the driver against `driver_fake.py`, a fake
SSH client that plays a shell and a full-screen program in the driver's
pseudo-terminal. It runs no real SSH client, Claude Code, herdr or tmux, so it
is safe in any account. It covers a normal run, a prompt that no step covers,
a timeout, a lost connection, an administrator account, a hold and a signal,
a dialog whose default is the wrong choice, keys lost when sent before the
program reads, `require` text that is missing, shown only outside the dialog,
or present, the screen in a stop event, and that no secret-looking text from
the fake reaches the results. **It shows nothing about a real SSH server or
Claude Code**, so each new pattern is first tested in a real run, with the
maintainer's consent.

### What the account can reach

Do this in the test account **before test 1, and again for each kind of
session**. The person responsible for each other account chooses the names to
check, such as a home directory, a shared folder, a socket or a local port, and
agrees to the connection checks. **Use only those names. Never list a directory or read a
file, and never guess a name.** For each path, replace `NAME`:

```sh
for right in r w x; do test "-$right" "NAME" && echo "$right yes" || echo "$right no"; done
```

For a named Unix socket, then a local TCP port, these connect and close without
sending anything. The result 0 means that the connection worked:

```sh
python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.settimeout(2); print(s.connect_ex(sys.argv[1]))' "NAME"
python3 -c 'import socket,sys; s=socket.socket(); s.settimeout(2); print(s.connect_ex(("127.0.0.1", int(sys.argv[1]))))' PORT
```

**Stop if the account can read, change or connect to anything real.** Record
only the kind of target and the result, not its name. The `x` result of a
directory means that known names inside it may be reachable, so ask the person
responsible for it.
This checks only the given names, at that moment. It does not show what else
can be reached, and "no" from a path that does not exist proves nothing.

### `CLAUDE_CONFIG_DIR` is not the default choice

The [authentication page](https://code.claude.com/docs/en/authentication.md),
checked on 2026-12-01, says that each configuration directory has its own
settings, history and login. On macOS it also gets its own Keychain entry. On
Linux, and as the macOS fallback, the login is in `.credentials.json` in that
directory. So this option **needs a new login, stores another real
credential**, and does not test the normal login. It also changes the paths
that the sandbox protects. It does not isolate the home directory, the shell
profile, the rest of the Keychain or managed settings.

**Unverified:** whether the second login affects the first, and whether
`/logout` removes everything. Use it only if a maintainer agrees. Keep it outside
the lab, and run `/logout` before deleting it.

## Steps for macOS and Linux (Isolated)

Only the preflight differs: it checks Seatbelt on macOS, and `bwrap`, its
namespaces and `socat` on Linux. Run these from the repository root. `LAB` must
not exist, must be inside the home directory and outside any git repository,
and must be at most 80 characters long.

```sh
cd prototypes/01-claude-session
python3 selftest.py
python3 preflight.py
python3 check_settings.py FILE...   # you choose the files; it prints key names only
export LAB="$HOME/leyline-p1"
python3 lab.py init "$LAB"
python3 listen.py "$LAB"            # leave it running
```

Pass each user, project, local and managed file that exists. The
[managed settings page](https://code.claude.com/docs/en/managed-settings.md)
lists the managed locations. The checker cannot read MDM or server-managed
settings. If one of these applies, or the checker exits with 1 or 2, do not
start, except for a planned user-settings case in the test account. It also
reports the generated settings file, because the session itself grants
`permissions.additionalDirectories` and `sandbox.filesystem.allowRead`. Any
other finding there is an error.

In a second terminal, in the same directory:

```sh
export LAB="$HOME/leyline-p1"
python3 "$LAB/probes/run.py" --control
python3 lab.py session "$LAB"
```

`--no-shell`, `--mode`, `--then`, `--env-case` and `--many-tools` change the
command as the tests say. Every check must say REACHED, with two exceptions. `env:other HERDR_*` has no
canary. On the Mac used to write the kit, the system stopped the copied `ssh`
(`clients:ssh:copy`), so it stays INCONCLUSIVE. Do not re-sign the copy.

Review both generated files, then run the printed command in the same shell.
Read the trust dialog before you answer it. **Without trust, hooks and other
settings may not load, so a test of them is INCONCLUSIVE.** Paste the printed prompt, and
approve only that exact command. Then exit Claude Code and run:

```sh
python3 "$LAB/probes/run.py" --control
python3 lab.py verify "$LAB"
```

To finish, exit every session, stop `listen.py` with Ctrl-C, and run
`python3 lab.py clean "$LAB"`. It removes only a lab whose marker names that
exact directory. Claude Code keeps its own transcripts and trust entry outside
the lab. The kit does not touch them.
