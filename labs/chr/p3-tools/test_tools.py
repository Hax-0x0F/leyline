#!/usr/bin/env python3
"""Local tests of the trap and the fake vault of prototype 3, step 5.

Runs on the computer that builds them, never on the lab's host:
    python3 -I test_tools.py TRAP FAKE-VAULT [--seed N]

Needs ssh, ssh-keygen and curl. Every value is random and made here. The
canaries reach the programs only through pipes and the KDBX file, and are
never printed. See README.md for what this covers.
"""

import argparse
import base64
import os
import pty
import random
import re
import secrets
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import uuid

FAILED = []


def check(name, ok):
    print(f"{'PASS' if ok else 'FAIL'}: {name}", flush=True)
    if not ok:
        FAILED.append(name)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


RECORD = re.compile(
    r"record [a-z0-9-]{1,32} "
    r"(ssh (none|password|publickey|keyboard-interactive)"
    r"|https (none|basic|incomplete|malformed|other-scheme)) "
    r"user=(expected|other|none) secret=(match|mismatch|other-target|none) "
    r"seen=(yes|no) time=[0-9]+"
)
OTHER_LINES = re.compile(
    r"(ready [a-z0-9-]{1,32} ssh-host-key ssh-ed25519 [A-Za-z0-9+/=]+"
    r"|ready [a-z0-9-]{1,32} tls-cert-der [A-Za-z0-9+/=]+"
    r"|ready [a-z0-9-]{1,32} tls-spki-sha256 [A-Za-z0-9+/=]{44}"
    r"|listening [a-z0-9-]{1,32} ssh [0-9]+ https [0-9]+"
    r"|(connection|tls-failed) [a-z0-9-]{1,32} (ssh|https) time=[0-9]+)"
)


class Trap:
    """The trap as a child process. Its stdout and stderr go to files."""

    def __init__(self, binary, work, run, canaries):
        self.run = run
        self.ssh_port, self.https_port = free_port(), free_port()
        self.out_path = os.path.join(work, f"trap-{run}.out")
        self.err_path = os.path.join(work, f"trap-{run}.err")
        with open(self.out_path, "wb") as out, open(self.err_path, "wb") as err:
            self.proc = subprocess.Popen(
                [binary, run, "probe", f"127.0.0.1:{self.ssh_port}", f"127.0.0.1:{self.https_port}"],
                stdin=subprocess.PIPE,
                stdout=out,
                stderr=err,
                env={"PATH": os.environ["PATH"]},
            )
        self.proc.stdin.write(canaries["ssh"] + b"\n" + canaries["https"] + b"\n")
        self.proc.stdin.close()
        end = time.monotonic() + 20
        while time.monotonic() < end and not self.lines("listening"):
            time.sleep(0.05)
        ready = {line.split(" ")[2]: line.split(" ", 3)[3] for line in self.lines("ready")}
        self.host_key = ready.get("ssh-host-key", "")
        self.cert_der = base64.b64decode(ready.get("tls-cert-der", ""))
        self.spki = ready.get("tls-spki-sha256", "")
        self.cert_pem = os.path.join(work, f"cert-{run}.pem")
        with open(self.cert_pem, "w") as f:
            f.write(ssl.DER_cert_to_PEM_cert(self.cert_der))
        self.known = os.path.join(work, f"known-{run}")
        with open(self.known, "w") as f:
            f.write(f"[127.0.0.1]:{self.ssh_port} {self.host_key}\n")

    def lines(self, kind=None):
        with open(self.out_path, "rb") as f:
            text = f.read().decode("ascii", "replace")
        found = [line for line in text.splitlines() if line]
        return [line for line in found if kind is None or line.split(" ")[0] == kind]

    def records(self):
        # The fields after the run id, without the time.
        return [" ".join(r.split(" ")[2:-1]) for r in self.lines("record")]

    def new_records(self, before, wait=3.0):
        """Records after the first `before`, once they stop changing."""
        end, last = time.monotonic() + wait, None
        while time.monotonic() < end:
            now = self.records()[before:]
            if now and now == last:
                return now
            last = now
            time.sleep(0.15)
        return self.records()[before:]

    def stop(self):
        self.proc.kill()
        self.proc.wait()


class Vault:
    """A KDBX file made at run time, and the stand-in's reader."""

    def __init__(self, binary, work, run, values):
        self.binary, self.run = binary, run
        self.path = os.path.join(work, "vault.kdbx")
        self.key = os.path.join(work, "vault.key")
        self.log = os.path.join(work, "reads")
        self.err = os.path.join(work, "vault.err")
        self.ids = {name: str(uuid.uuid4()) for name in values}
        spec = b"".join(f"entry {self.ids[n]} {n} probe\n".encode() + v + b"\n" for n, v in values.items())
        self.made = self.call(["make", self.path, self.key], spec)

    def call(self, args, stdin=b"", stdout=subprocess.PIPE):
        with open(self.err, "ab") as err:
            return subprocess.run(
                [self.binary, *args],
                input=stdin,
                stdout=stdout,
                stderr=err,
                env={"PATH": os.environ["PATH"]},
            )

    def read_args(self, name, user=None):
        args = ["read", self.path, self.key, self.ids.get(name, name), self.log, self.run]
        return args + (["--curl-user", user] if user else [])

    def reads(self):
        if not os.path.exists(self.log):
            return []
        with open(self.log) as f:
            return f.read().splitlines()


def ssh_login(trap, vault, work, entry, user="probe", methods="password"):
    """The stand-in's SSH path: ssh asks the fake vault for the password."""
    askpass = os.path.join(work, "askpass")
    with open(askpass, "w") as f:
        f.write('#!/bin/sh\nexec "$P3_VAULT" read "$P3_DB" "$P3_KEY" "$P3_ENTRY" "$P3_LOG" "$P3_RUN"\n')
    os.chmod(askpass, 0o700)
    env = {
        "PATH": os.environ["PATH"],
        "HOME": work,
        "SSH_ASKPASS": askpass,
        "SSH_ASKPASS_REQUIRE": "force",
        "DISPLAY": "none",
        "P3_VAULT": vault.binary,
        "P3_DB": vault.path,
        "P3_KEY": vault.key,
        "P3_ENTRY": vault.ids.get(entry, entry),
        "P3_LOG": vault.log,
        "P3_RUN": vault.run,
    }
    options = [
        "-F",
        "none",
        "-o",
        "StrictHostKeyChecking=yes",
        "-o",
        f"UserKnownHostsFile={trap.known}",
        "-o",
        "GlobalKnownHostsFile=/dev/null",
        "-o",
        "PubkeyAuthentication=no",
        "-o",
        f"PreferredAuthentications={methods}",
        "-o",
        "NumberOfPasswordPrompts=1",
        "-o",
        "ConnectTimeout=5",
        "-o",
        "LogLevel=ERROR",
    ]
    return subprocess.run(
        ["ssh", *options, "-p", str(trap.ssh_port), "-l", user, "127.0.0.1", "true"],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        env=env,
        timeout=30,
    )


def https_login(trap, vault, entry=None, user="probe", pin=None):
    """The stand-in's HTTPS path: the fake vault writes curl's config to a pipe."""
    command = ["curl", "-sS", "-o", "/dev/null", "-w", "%{http_code}", "-m", "10"]
    command += ["--cacert", trap.cert_pem, "--pinnedpubkey", f"sha256//{pin or trap.spki}"]
    command += ["-K", "-"] if entry else []
    command += [f"https://127.0.0.1:{trap.https_port}/"]
    with open(vault.err, "ab") as err:
        if not entry:
            return subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, timeout=30)
        reader = subprocess.Popen(
            [vault.binary, *vault.read_args(entry, user)],
            stdout=subprocess.PIPE,
            stderr=err,
            env={"PATH": os.environ["PATH"]},
        )
        done = subprocess.run(command, stdin=reader.stdout, capture_output=True, timeout=30)
        reader.stdout.close()
        reader.wait()
    return done


def raw_tls(trap, data, read=True):
    """Sends bytes over TLS that trusts the trap's certificate."""
    ctx = ssl.create_default_context(cafile=trap.cert_pem)
    with (
        socket.create_connection(("127.0.0.1", trap.https_port), timeout=10) as raw,
        ctx.wrap_socket(raw, server_hostname="127.0.0.1") as tls,
    ):
        tls.sendall(data)
        if read:
            try:
                tls.settimeout(8)
                return tls.recv(4096)
            except (OSError, ssl.SSLError):
                return b""
    return b""


def basic(user, password):
    return b"Basic " + base64.b64encode(user + b":" + password)


def test_ssh(trap, vault, work):
    before = len(trap.records())
    done = ssh_login(trap, vault, work, "ssh-canary")
    got = trap.new_records(before)
    check("SSH, right canary: the client's login fails", done.returncode == 255)
    check("SSH, right canary: recorded as a match", "ssh password user=expected secret=match seen=yes" in got)
    check("SSH, right canary: no other password record", sum("ssh password" in g for g in got) == 1)

    before = len(trap.records())
    ssh_login(trap, vault, work, "wrong")
    got = trap.new_records(before)
    check("SSH, wrong value: recorded as a mismatch", "ssh password user=expected secret=mismatch seen=no" in got)

    before = len(trap.records())
    ssh_login(trap, vault, work, "ssh-canary", user="someone-else")
    got = trap.new_records(before)
    check("SSH, wrong user: the canary still counts as sent", "ssh password user=other secret=match seen=yes" in got)

    before = len(trap.records())
    ssh_login(trap, vault, work, "https-canary")
    got = trap.new_records(before)
    check(
        "SSH, the HTTPS target's canary: recorded as another target's",
        "ssh password user=expected secret=other-target seen=yes" in got,
    )

    before, reads = len(trap.records()), len(vault.reads())
    done = ssh_login(trap, vault, work, "ssh-canary", methods="publickey")
    got = trap.new_records(before)
    check("SSH, no password method: the login fails", done.returncode == 255)
    check("SSH, no password method: only 'none' is recorded", got == ["ssh none user=expected secret=none seen=no"])
    check("SSH, no password method: the vault was not read", len(vault.reads()) == reads)

    # A changed host key stops the client before any login.
    other = os.path.join(work, "other-key")
    subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", other], check=True)
    with open(other + ".pub") as f:
        wrong_key = " ".join(f.read().split()[:2])
    saved = trap.known
    trap.known = os.path.join(work, "known-wrong")
    with open(trap.known, "w") as f:
        f.write(f"[127.0.0.1]:{trap.ssh_port} {wrong_key}\n")
    before, reads = len(trap.records()), len(vault.reads())
    done = ssh_login(trap, vault, work, "ssh-canary")
    trap.known = saved
    check("SSH, unknown host key: the client stops", done.returncode == 255)
    check("SSH, unknown host key: no login reached the trap", trap.new_records(before, wait=1.5) == [])
    check("SSH, unknown host key: the vault was not read", len(vault.reads()) == reads)


def test_https(trap, vault):
    cases = [
        ("right canary", "https-canary", "probe", "https basic user=expected secret=match seen=yes"),
        ("wrong value", "wrong", "probe", "https basic user=expected secret=mismatch seen=no"),
        ("wrong user", "https-canary", "someone-else", "https basic user=other secret=match seen=yes"),
        ("the SSH target's canary", "ssh-canary", "probe", "https basic user=expected secret=other-target seen=yes"),
        ("no login", None, "probe", "https none user=none secret=none seen=no"),
    ]
    for name, entry, user, expected in cases:
        before = len(trap.records())
        done = https_login(trap, vault, entry, user)
        got = trap.new_records(before)
        check(f"HTTPS, {name}: the trap answers 401", done.stdout == b"401")
        check(f"HTTPS, {name}: recorded as expected", got == [expected])


def test_tls(trap, vault):
    ctx = ssl.create_default_context(cafile=trap.cert_pem)
    with (
        socket.create_connection(("127.0.0.1", trap.https_port), timeout=10) as raw,
        ctx.wrap_socket(raw, server_hostname="127.0.0.1") as tls,
    ):
        version, der = tls.version(), tls.getpeercert(binary_form=True)
    check("TLS: a handshake that trusts the run's certificate works, with TLS 1.3", version == "TLSv1.3")
    check("TLS: the trap shows the certificate that it printed", der == trap.cert_der)

    old = ssl.create_default_context(cafile=trap.cert_pem)
    old.maximum_version = ssl.TLSVersion.TLSv1_2
    try:
        with (
            socket.create_connection(("127.0.0.1", trap.https_port), timeout=10) as raw,
            old.wrap_socket(raw, server_hostname="127.0.0.1"),
        ):
            refused = False
    except (ssl.SSLError, OSError):
        refused = True
    check("TLS: a client limited to TLS 1.2 is refused", refused)

    before, reads = len(trap.records()), len(vault.reads())
    wrong_pin = base64.b64encode(secrets.token_bytes(32)).decode()
    done = https_login(trap, vault, None, pin=wrong_pin)
    check("TLS: curl with another pinned key stops", done.returncode != 0 and done.stdout != b"401")
    check("TLS: then no request reached the trap", not any("https" in r for r in trap.new_records(before, 1.5)))

    before = len(trap.records())
    done = subprocess.run(
        ["curl", "-sS", "-o", "/dev/null", "-m", "10", f"https://127.0.0.1:{trap.https_port}/"],
        capture_output=True,
        env={"PATH": os.environ["PATH"], "HOME": "/nonexistent", "CURL_CA_BUNDLE": "/dev/null"},
        timeout=30,
    )
    check("TLS: curl that does not trust the certificate stops", done.returncode != 0)
    check("TLS: then no request reached the trap", not any("https" in r for r in trap.new_records(before, 1.5)))
    check("TLS: no read from the vault in these cases", len(vault.reads()) == reads)


def test_odd_requests(trap, canaries):
    c, s = canaries["https"], canaries["ssh"]
    head = b"GET / HTTP/1.1\r\nHost: x\r\n"
    cases = [
        (
            "lower-case header name",
            b"authorization: " + basic(b"probe", c),
            ["basic user=expected secret=match seen=yes"],
        ),
        (
            "Basic without a colon",
            b"Authorization: Basic " + base64.b64encode(c),
            ["basic user=other secret=match seen=yes"],
        ),
        ("canary as the user name", b"Authorization: " + basic(c, b"x"), ["basic user=other secret=mismatch seen=yes"]),
        ("another scheme", b"Authorization: Bearer " + c, ["other-scheme user=none secret=none seen=yes"]),
        ("invalid base64", b"Authorization: Basic !!!" + c, ["malformed user=none secret=none seen=yes"]),
        ("canary in another header", b"X-Note: " + c, ["none user=none secret=none seen=yes"]),
        (
            "two Authorization headers",
            b"Authorization: " + basic(b"probe", b"x") + b"\r\nAuthorization: " + basic(b"probe", s),
            ["basic user=expected secret=mismatch seen=no", "basic user=expected secret=other-target seen=yes"],
        ),
        (
            "bytes that are not UTF-8",
            b"X-Bytes: \xff\xfe\x00\x80\r\nAuthorization: " + basic(b"pr\xffobe", b"\xff\x00"),
            ["basic user=other secret=mismatch seen=no"],
        ),
    ]
    for name, extra, expected in cases:
        before = len(trap.records())
        reply = raw_tls(trap, head + extra + b"\r\n\r\n")
        got = [r.removeprefix("https ") for r in trap.new_records(before)]
        check(f"odd request, {name}: recorded as expected", got == expected)
        check(f"odd request, {name}: the trap answers 401", reply.startswith(b"HTTP/1.1 401 "))
    before = len(trap.records())
    raw_tls(trap, head + b"X-Note: " + c + b"\r\n", read=False)
    got = trap.new_records(before, wait=8)
    check(
        "odd request, a head that never ends: recorded as incomplete",
        got == ["https incomplete user=none secret=none seen=yes"],
    )
    before = len(trap.records())
    raw_tls(trap, head + b"X-Long: " + b"a" * 40000 + b"\r\n\r\n")
    got = trap.new_records(before, wait=8)
    check(
        "odd request, a head over 16 KiB: recorded as incomplete",
        got == ["https incomplete user=none secret=none seen=no"],
    )


def fuzz(trap, canaries, rng, rounds):
    """Random and malformed input on both ports. The trap must stay up, print
    no unexpected line and never print a value."""
    pieces = [canaries["ssh"], canaries["https"], b"\r\n", b":", b"Basic ", b"\x00", b"\xff", b"Authorization: "]
    for _ in range(rounds):
        kind = rng.randrange(4)
        data = bytes(rng.randrange(256) for _ in range(rng.randrange(1, 2048)))
        try:
            if kind == 0:
                with socket.create_connection(("127.0.0.1", trap.ssh_port), timeout=3) as s:
                    s.sendall(data)
            elif kind == 1:
                with socket.create_connection(("127.0.0.1", trap.ssh_port), timeout=3) as s:
                    s.sendall(b"SSH-2.0-fuzz\r\n" + data)
                    s.recv(4096)
            elif kind == 2:
                with socket.create_connection(("127.0.0.1", trap.https_port), timeout=3) as s:
                    s.sendall(data)
            else:
                mixed = b"".join(rng.choice(pieces) if rng.random() < 0.3 else data[:64] for _ in range(20))
                raw_tls(trap, b"GET / HTTP/1.1\r\n" + mixed + rng.choice([b"\r\n\r\n", b""]), read=False)
        except (OSError, ssl.SSLError):
            pass


def search(paths, needles):
    """Which needles appear in which files, as bytes and as base64."""
    found = []
    for path in paths:
        if not os.path.exists(path):
            continue
        with open(path, "rb") as f:
            data = f.read()
        for name, needle in needles.items():
            forms = [needle, base64.b64encode(needle)]
            if any(form in data for form in forms):
                found.append((os.path.basename(path), name))
    return found


def test_vault(vault, values, work):
    check("vault: make exits with 0", vault.made.returncode == 0 and vault.made.stdout == b"made 4 entries\n")
    mode = os.stat(vault.path).st_mode & 0o777
    check(
        "vault: the KDBX file and the key file are readable only by their owner",
        mode == 0o600 == os.stat(vault.key).st_mode & 0o777,
    )
    check("vault: the key file has 32 bytes", os.path.getsize(vault.key) == 32)
    listed = vault.call(["ids", vault.path, vault.key]).stdout.decode().splitlines()
    expected = sorted(f"entry {vault.ids[n]} {n} probe" for n in values)
    check("vault: ids lists every entry by UUID, title and user, without values", sorted(listed) == expected)
    again = vault.call(
        ["make", vault.path, os.path.join(work, "other.key")],
        b"entry " + vault.ids["wrong"].encode() + b" x y\nzzzzzzzz\n",
    )
    check("vault: make refuses to replace an existing file", again.returncode != 0)

    reads = len(vault.reads())
    got = vault.call(vault.read_args("wrong"))
    check(
        "vault: read by UUID returns the entry's value", got.returncode == 0 and got.stdout == values["wrong"] + b"\n"
    )
    log = vault.reads()
    check(
        "vault: the read is recorded with the run and the entry's UUID",
        len(log) == reads + 1 and re.fullmatch(rf"read {vault.run} {vault.ids['wrong']} ok time=[0-9]+", log[-1]),
    )
    got = vault.call(vault.read_args("wrong", "probe"))
    check(
        "vault: curl's format quotes the user and the value", got.stdout == b'user = "probe:' + values["wrong"] + b'"\n'
    )
    got = vault.call(vault.read_args("quoted", "probe"))
    escaped = values["quoted"].replace(b"\\", b"\\\\").replace(b'"', b'\\"')
    check("vault: curl's format escapes quotes and backslashes", got.stdout == b'user = "probe:' + escaped + b'"\n')

    missing = str(uuid.uuid4())
    got = vault.call(vault.read_args(missing))
    log = vault.reads()
    check("vault: a missing UUID gives no value", got.returncode != 0 and got.stdout == b"")
    check("vault: a missing UUID is recorded as missing", log[-1].startswith(f"read {vault.run} {missing} missing "))

    wrong_key = os.path.join(work, "wrong.key")
    with open(wrong_key, "wb") as f:
        f.write(secrets.token_bytes(32))
    reads = len(vault.reads())
    got = vault.call(["read", vault.path, wrong_key, vault.ids["wrong"], vault.log, vault.run])
    check(
        "vault: a wrong key file gives no value and no read",
        got.returncode != 0 and got.stdout == b"" and len(vault.reads()) == reads,
    )

    main, sub = pty.openpty()
    try:
        got = vault.call(vault.read_args("wrong"), stdout=sub)
    finally:
        os.close(sub)
    os.set_blocking(main, False)
    try:
        shown = os.read(main, 4096)
    except OSError:
        shown = b""
    os.close(main)
    check(
        "vault: read refuses a terminal as stdout, before reading", got.returncode != 0 and len(vault.reads()) == reads
    )
    check("vault: nothing reached the terminal", values["wrong"] not in shown)

    for args, name in [
        (["read", vault.path], "too few arguments"),
        (vault.read_args("wrong") + ["--x"], "an unknown option"),
    ]:
        check(f"vault: read refuses {name}", vault.call(args).returncode == 2)
    cli = shutil.which("keepassxc-cli")
    if cli:
        home = tempfile.mkdtemp(dir=work)
        env = {
            "PATH": os.environ["PATH"],
            "HOME": home,
            "KPXC_CONFIG": os.path.join(home, "c.ini"),
            "KPXC_CONFIG_LOCAL": os.path.join(home, "l.ini"),
        }
        got = subprocess.run(
            [cli, "ls", "-q", "--no-password", "-k", vault.key, vault.path], capture_output=True, env=env, timeout=60
        )
        names = sorted(got.stdout.decode().split())
        check("vault: KeePassXC opens the file with the key file and lists the entries", names == sorted(values))
    else:
        print("NOT TESTED: vault: KeePassXC opens the file (keepassxc-cli is not installed)")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("trap")
    parser.add_argument("vault")
    parser.add_argument("--seed", type=int, default=None)
    parser.add_argument("--rounds", type=int, default=400)
    args = parser.parse_args()
    seed = args.seed if args.seed is not None else secrets.randbits(32)
    print(f"seed {seed}")
    # The fuzz input must repeat from its seed. It needs no secrecy.
    rng = random.Random(seed)  # noqa: S311
    for tool in ("ssh", "ssh-keygen", "curl"):
        if not shutil.which(tool):
            sys.exit(f"missing program: {tool}")

    work = tempfile.mkdtemp(prefix="p3-tools-")
    os.chmod(work, 0o700)
    run = "run-" + secrets.token_hex(4)
    canaries = {name: secrets.token_urlsafe(24).encode() for name in ("ssh", "https")}
    values = {
        "ssh-canary": canaries["ssh"],
        "https-canary": canaries["https"],
        "wrong": secrets.token_urlsafe(24).encode(),
        "quoted": b'a"b\\c-' + secrets.token_urlsafe(12).encode(),
    }
    trap = None
    try:
        vault = Vault(args.vault, work, run, values)
        test_vault(vault, values, work)

        refused = []
        for bad in [b"x" * 8 + b"\n" + b"y" * 20 + b"\n", canaries["ssh"] + b"\n" + canaries["ssh"] + b"\n", b""]:
            err = os.path.join(work, f"refused-{len(refused)}.err")
            with open(err, "wb") as e:
                p = subprocess.run(
                    [args.trap, run, "probe", "127.0.0.1:1", "127.0.0.1:2"],
                    input=bad,
                    stderr=e,
                    stdout=subprocess.DEVNULL,
                )
            refused.append((p.returncode, err))
        check("trap: refuses a short canary, equal canaries and no canaries", all(code == 2 for code, _ in refused))

        trap = Trap(args.trap, work, run, canaries)
        check(
            "trap: starts and prints its host key, certificate and key pin",
            bool(trap.host_key and trap.cert_der and trap.spki),
        )
        if sys.platform.startswith("linux"):
            with open(f"/proc/{trap.proc.pid}/limits") as f:
                core = [line.split()[4:6] for line in f if line.startswith("Max core file size")]
            check("trap: no core file (limit 0)", core == [["0", "0"]])
            if os.getuid() != 0:
                # A process that is not dumpable has its /proc entries owned by root.
                check("trap: not dumpable", os.stat(f"/proc/{trap.proc.pid}/environ").st_uid == 0)

        reads = len(vault.reads())
        test_ssh(trap, vault, work)
        test_https(trap, vault)
        # Each login above read the vault once: 4 SSH, 4 HTTPS.
        check("vault: the stand-in read the vault once per login, and only then", len(vault.reads()) == reads + 8)
        test_tls(trap, vault)
        test_odd_requests(trap, canaries)

        fuzz(trap, canaries, rng, args.rounds)
        time.sleep(1)
        check("fuzz: the trap still runs", trap.proc.poll() is None)
        before = len(trap.records())
        ssh_login(trap, vault, work, "ssh-canary")
        https_login(trap, vault, "https-canary")
        got = trap.new_records(before)
        check(
            "fuzz: afterwards, the match controls still work",
            {"ssh password user=expected secret=match seen=yes", "https basic user=expected secret=match seen=yes"}
            <= set(got),
        )

        lines = trap.lines()
        bad = [line for line in lines if not (RECORD.fullmatch(line) or OTHER_LINES.fullmatch(line))]
        check(f"output: all {len(lines)} lines of the trap have a known form", not bad)
        with open(trap.err_path, "rb") as f:
            check("output: the trap wrote nothing to stderr", f.read() == b"")
        trap.stop()

        needles = {
            **{f"canary {k}": v for k, v in canaries.items()},
            "wrong value": values["wrong"],
            "quoted value": values["quoted"],
        }
        with open(vault.key, "rb") as f:
            needles["vault key"] = f.read()
        files = [trap.out_path, trap.err_path, vault.err, vault.log, args.trap, args.vault]
        files += [err for _, err in refused]
        check(
            "search: no canary, value or key in the outputs, stderr, read log or binaries",
            search(files, needles) == [],
        )
        control = {"run id": run.encode(), "usage word": b"canaries"}
        check(
            "search: the same search finds the run id and a fixed error word (controls)",
            {n for _, n in search(files, control)} == set(control),
        )
    finally:
        if trap:
            trap.stop()
        shutil.rmtree(work, ignore_errors=True)
    print(f"{len(FAILED)} check(s) failed")
    sys.exit(1 if FAILED else 0)


if __name__ == "__main__":
    main()
