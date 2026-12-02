#!/usr/bin/env python3
"""Prototype 5: is Leyline's way of running `bw` isolated?

Starts a disposable Vaultwarden server on 127.0.0.1, registers synthetic
accounts, and runs `bw` the way Leyline's helper would: a separate
BITWARDENCLI_APPDATA_DIR and HOME, an environment built from nothing, the
master password through a pipe, and the session key in the environment.
A second, equally synthetic `bw` session stands in for the person's own.

Never run this with the person's own `bw` data: every `bw` here gets its
own directories inside a new temporary folder, and BW_SESSION is never
taken from the caller's environment.

Usage: python3 -I run.py --context NAME [--update]
"""

from __future__ import annotations

import argparse
import base64
import ctypes
import hashlib
import json
import os
import secrets
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
IMAGE = "vaultwarden/server@sha256:2c45fafac6673687cfd50408c537e966d89fa6c53f21dc6de6a4ff5c2a175630"
LABEL = "leyline.lab=p5-bw"
RESULTS = HERE / "results.txt"


# --------------------------------------------------------------------------
# Results


class Results:
    def __init__(self) -> None:
        self.lines: list[str] = []

    def add(self, test_id: str, status: str, text: str) -> None:
        if status not in {"PASS", "FAIL", "NOTE", "NOT TESTED"}:
            raise ValueError(status)
        line = f"{test_id} {status}: {text}"
        self.lines.append(line)
        print(line, flush=True)

    def check(self, test_id: str, ok: bool, text: str, detail: str = "") -> None:
        self.add(test_id, "PASS" if ok else "FAIL", text if ok or not detail else f"{text} ({detail})")


# --------------------------------------------------------------------------
# Process watcher: what other processes of this user, and `ps`, can see


libc = ctypes.CDLL(None, use_errno=True)


def procargs(pid: int) -> list[bytes] | None:
    """Arguments and environment of a process, as KERN_PROCARGS2 gives them."""
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    size = ctypes.c_size_t(1 << 20)
    buf = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return None
    data = buf.raw[: size.value]
    return [p for p in data[4:].split(b"\0") if p]


class Watcher(threading.Thread):
    """Samples `ps` (arguments, as any local user sees them) and the
    arguments and environment of this user's processes, until stopped.
    Lines are kept in memory only and never printed."""

    def __init__(self) -> None:
        super().__init__(daemon=True)
        self.ps_lines: set[bytes] = set()
        self.own_strings: set[bytes] = set()
        self.samples = 0
        self.stop_flag = threading.Event()
        self.uid = os.getuid()

    def run(self) -> None:
        while not self.stop_flag.is_set():
            out = subprocess.run(
                ["/bin/ps", "-axww", "-o", "uid=,pid=,command="],
                capture_output=True,
                check=False,
            ).stdout
            for line in out.splitlines():
                self.ps_lines.add(line)
                fields = line.split(None, 2)
                if len(fields) >= 2 and fields[0] == str(self.uid).encode():
                    pid = int(fields[1])
                    if pid != os.getpid():
                        strings = procargs(pid)
                        if strings:
                            self.own_strings.update(strings)
            self.samples += 1
            time.sleep(0.02)

    def stop(self) -> None:
        self.stop_flag.set()
        self.join()

    def found(self, marker: str) -> tuple[bool, bool]:
        """(in `ps` arguments, in this user's arguments or environment)"""
        m = marker.encode()
        return any(m in line for line in self.ps_lines), any(m in s for s in self.own_strings)


# --------------------------------------------------------------------------
# The lab


def run(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, check=False, **kw)


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Lab:
    def __init__(self, context: str, root: Path) -> None:
        self.context = context
        self.root = root
        self.name = f"ley-p5-bw-{secrets.token_hex(4)}"
        self.port = free_port()
        self.url = f"https://127.0.0.1:{self.port}"
        self.tls = root / "tls"
        self.started = False

    def docker(self, *args: str) -> subprocess.CompletedProcess:
        return run(["docker", "--context", self.context, *args])

    def check_context(self) -> str:
        r = self.docker("context", "inspect", self.context, "--format", "{{.Endpoints.docker.Host}}")
        host = r.stdout.strip()
        if r.returncode != 0 or not host.startswith("unix://"):
            sys.exit(f"Docker context {self.context!r} must be a local unix socket, got {host!r}")
        return host

    def make_tls(self) -> None:
        """A throwaway CA and a certificate for 127.0.0.1, valid for 2 days."""
        self.tls.mkdir(mode=0o700)
        o = "/usr/bin/openssl" if Path("/usr/bin/openssl").exists() else "openssl"
        t = self.tls
        (t / "ext.cnf").write_text(
            "subjectAltName=IP:127.0.0.1\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n"
            "keyUsage=critical,digitalSignature,keyEncipherment\n"
            "subjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n"
        )
        steps = [
            [
                o,
                "req",
                "-x509",
                "-newkey",
                "rsa:2048",
                "-nodes",
                "-days",
                "2",
                "-subj",
                "/CN=leyline p5 throwaway CA",
                "-keyout",
                t / "ca.key",
                "-out",
                t / "ca.pem",
                "-addext",
                "basicConstraints=critical,CA:TRUE",
                "-addext",
                "keyUsage=critical,keyCertSign",
                "-addext",
                "subjectKeyIdentifier=hash",
            ],
            [
                o,
                "req",
                "-newkey",
                "rsa:2048",
                "-nodes",
                "-subj",
                "/CN=127.0.0.1",
                "-keyout",
                t / "key.pem",
                "-out",
                t / "srv.csr",
            ],
            [
                o,
                "x509",
                "-req",
                "-in",
                t / "srv.csr",
                "-CA",
                t / "ca.pem",
                "-CAkey",
                t / "ca.key",
                "-CAcreateserial",
                "-days",
                "2",
                "-extfile",
                t / "ext.cnf",
                "-out",
                t / "cert.pem",
            ],
        ]
        for s in steps:
            r = run([str(x) for x in s])
            if r.returncode != 0:
                sys.exit(f"openssl failed: {r.stderr[-300:]}")
        # Vaultwarden runs as root in the container, but the files are
        # mounted read-only, so they only need to be readable.
        for f in ("key.pem", "cert.pem"):
            (t / f).chmod(0o644)
        t.chmod(0o755)

    def up(self) -> None:
        self.make_tls()
        r = self.docker(
            "run",
            "-d",
            "--name",
            self.name,
            "--label",
            LABEL,
            "-p",
            f"127.0.0.1:{self.port}:80",
            "-v",
            f"{self.tls}:/ssl:ro",
            "-e",
            'ROCKET_TLS={certs="/ssl/cert.pem",key="/ssl/key.pem"}',
            "-e",
            f"DOMAIN={self.url}",
            "-e",
            "SIGNUPS_ALLOWED=true",
            "-e",
            "I_REALLY_WANT_VOLATILE_STORAGE=true",
            IMAGE,
        )
        if r.returncode != 0:
            sys.exit(f"docker run failed: {r.stderr[-400:]}")
        self.started = True
        ctx = ssl.create_default_context(cafile=str(self.tls / "ca.pem"))
        for _ in range(120):
            try:
                with urllib.request.urlopen(f"{self.url}/alive", context=ctx, timeout=2) as resp:  # noqa: S310 - fixed https URL on 127.0.0.1
                    if resp.status == 200:
                        return
            except (urllib.error.URLError, ConnectionError, OSError):
                pass
            time.sleep(0.5)
        sys.exit("Vaultwarden did not start:\n" + self.logs()[-1500:])

    def bindings(self) -> str:
        return self.docker("port", self.name).stdout.strip()

    def version(self) -> str:
        ctx = ssl.create_default_context(cafile=str(self.tls / "ca.pem"))
        with urllib.request.urlopen(f"{self.url}/api/version", context=ctx, timeout=5) as resp:  # noqa: S310 - fixed https URL on 127.0.0.1
            return json.loads(resp.read())

    def logs(self) -> str:
        r = self.docker("logs", self.name)
        return r.stdout + r.stderr

    def down(self) -> None:
        if self.started:
            # Remove only the container this run created, by name and label.
            r = self.docker("ps", "-aq", "--filter", f"name=^{self.name}$", "--filter", f"label={LABEL}")
            for cid in r.stdout.split():
                self.docker("rm", "-f", cid)


# --------------------------------------------------------------------------
# `bw`, as Leyline's helper would run it


class Bw:
    def __init__(self, name: str, root: Path, bw: str, node_dir: str, ca: Path, appdata: Path | None = None) -> None:
        self.name = name
        self.bw = bw
        self.home = root / f"{name}-home"
        self.appdata = appdata or root / f"{name}-appdata"
        self.tmp = self.home / "tmp"
        for d in (self.home, self.appdata, self.tmp):
            d.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.node_dir = node_dir
        self.ca = ca
        self.session: str | None = None
        self.streams: list[tuple[str, str, str]] = []  # (command, stdout, stderr)

    def env(self, session: str | None) -> dict[str, str]:
        # Built from nothing: nothing of the caller's environment, and so no
        # BW_SESSION, reaches `bw`.
        env = {
            "PATH": f"{self.node_dir}:/usr/bin:/bin",
            "HOME": str(self.home),
            "TMPDIR": str(self.tmp),
            "BITWARDENCLI_APPDATA_DIR": str(self.appdata),
            "NODE_EXTRA_CA_CERTS": str(self.ca),
            "LANG": "C",
        }
        if session:
            env["BW_SESSION"] = session
        return env

    def __call__(
        self,
        *args: str,
        password: str | None = None,
        session: str | None = None,
        stdin: str | None = None,
        timeout: int = 120,
    ) -> subprocess.CompletedProcess:
        # --nointeraction: a locked vault or a bad key must fail, never
        # wait for a master password prompt. stdin is closed unless used.
        cmd = [self.bw, "--nointeraction", *args]
        fds: tuple[int, ...] = ()
        r_fd = None
        if password is not None:
            # The master password goes through a pipe, named as /dev/fd/N.
            # It is never an argument, an environment variable or a file.
            r_fd, w_fd = os.pipe()
            os.write(w_fd, password.encode())
            os.close(w_fd)
            cmd += ["--passwordfile", f"/dev/fd/{r_fd}"]
            fds = (r_fd,)
        try:
            p = subprocess.run(
                cmd,
                input=stdin if stdin is not None else "",
                capture_output=True,
                text=True,
                check=False,
                env=self.env(session),
                pass_fds=fds,
                cwd=self.home,
                timeout=timeout,
            )
        finally:
            if r_fd is not None:
                os.close(r_fd)
        self.streams.append((" ".join(args[:2]), p.stdout, p.stderr))
        return p

    def status(self, session: str | None) -> str:
        p = self("status", session=session)
        try:
            return json.loads(p.stdout.strip().splitlines()[-1])["status"]
        except (ValueError, IndexError, KeyError):
            return "error"

    def get_item(self, item_id: str, session: str | None) -> dict | None:
        p = self("get", "item", item_id, session=session)
        if p.returncode != 0:
            return None
        try:
            return json.loads(p.stdout)
        except ValueError:
            return None

    def create_item(self, item: dict, session: str) -> str:
        enc = base64.b64encode(json.dumps(item).encode()).decode()
        p = self("create", "item", session=session, stdin=enc)
        if p.returncode != 0:
            sys.exit(f"create item failed: {p.stderr[-300:]}")
        return json.loads(p.stdout)["id"]


def tree_digest(path: Path) -> dict[str, str]:
    out = {}
    for f in sorted(path.rglob("*")):
        if f.is_file():
            out[str(f.relative_to(path))] = hashlib.sha256(f.read_bytes()).hexdigest()
    return out


def files_containing(root: Path, markers: dict[str, str]) -> dict[str, list[str]]:
    """For each marker label, the files under root that contain its value,
    also as base64."""
    hits: dict[str, list[str]] = {k: [] for k in markers}
    for f in sorted(root.rglob("*")):
        if not f.is_file():
            continue
        data = f.read_bytes()
        for label, value in markers.items():
            v = value.encode()
            forms = (v, base64.b64encode(v))
            if any(x in data for x in forms):
                hits[label].append(str(f.relative_to(root)))
    return hits


# --------------------------------------------------------------------------
# The tests


def register(lab: Lab, node: str, email: str, password: str) -> None:
    payload = json.dumps({"server": lab.url, "email": email, "password": password})
    env = {"PATH": "/usr/bin:/bin", "NODE_EXTRA_CA_CERTS": str(lab.tls / "ca.pem"), "HOME": str(lab.root)}
    r = run([node, str(HERE / "register.mjs")], input=payload, env=env)
    if r.returncode != 0:
        sys.exit(f"registration failed: {r.stderr[-300:]}")


class ServePoller(threading.Thread):
    """Keeps asking the other session's `bw serve` for one item."""

    def __init__(self, port: int, item_id: str, password: str) -> None:
        super().__init__(daemon=True)
        self.url = f"http://127.0.0.1:{port}/object/item/{item_id}"
        self.password = password
        self.ok = 0
        self.failed = 0
        self.stop_flag = threading.Event()

    def once(self) -> bool:
        try:
            with urllib.request.urlopen(self.url, timeout=10) as resp:  # noqa: S310 - fixed http URL of bw serve on 127.0.0.1
                body = json.loads(resp.read())
            return body.get("success") is True and body["data"]["login"]["password"] == self.password
        except (urllib.error.URLError, OSError, ValueError, KeyError, TypeError):
            return False

    def run(self) -> None:
        while not self.stop_flag.is_set():
            if self.once():
                self.ok += 1
            else:
                self.failed += 1
            time.sleep(0.1)

    def stop(self) -> None:
        self.stop_flag.set()
        self.join()


def marker(kind: str) -> str:
    return f"lp5{kind}{secrets.token_hex(12)}"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--context", required=True, help="Docker context; must be a local unix socket")
    ap.add_argument("--update", action="store_true", help="replace results.txt")
    ap.add_argument("--keep", action="store_true", help="keep the temporary folder (never the container)")
    args = ap.parse_args()

    bw = shutil.which("bw")
    node = shutil.which("node")
    if not bw or not node:
        sys.exit("needs bw and node in PATH")
    if "BW_SESSION" in os.environ:
        print("note: BW_SESSION is set in this shell; it is never passed to any bw here", flush=True)

    res = Results()
    root = Path(tempfile.mkdtemp(prefix="leyline-p5-bw-"))
    lab = Lab(args.context, root)
    host = lab.check_context()
    watcher = Watcher()
    serve = None
    try:
        lab.up()
        bindings = lab.bindings()
        res.check(
            "S1",
            bool(bindings) and all(b.split("->")[-1].strip().startswith("127.0.0.1:") for b in bindings.splitlines()),
            "the test server listens only on 127.0.0.1",
            bindings,
        )

        bw_version = (
            run(
                [bw, "--version"],
                env={
                    "PATH": f"{Path(node).parent}:/usr/bin:/bin",
                    "HOME": str(root),
                    "BITWARDENCLI_APPDATA_DIR": str(root / "v"),
                },
            )
            .stdout.strip()
            .splitlines()[-1]
        )
        versions = (
            f"bw {bw_version}, Vaultwarden {lab.version()}, node {run([node, '--version']).stdout.strip()}, "
            f"image {IMAGE.split('@')[1][:19]}…"
        )
        print(f"versions: {versions}; docker {host}", flush=True)

        pw = {"alice": marker("pw"), "bob": marker("pw")}
        for u, p in pw.items():
            register(lab, node, f"{u}@example.com", p)

        ca = lab.tls / "ca.pem"
        node_dir = str(Path(node).parent)
        other = Bw("other", root, bw, node_dir, ca)  # stands in for the person's own session
        ley = Bw("leyline", root, bw, node_dir, ca)  # Leyline's helper
        for b in (other, ley):
            b("config", "server", lab.url)

        watcher.start()

        # Control for the watcher: a process with a marker in its arguments
        # and another in its environment must be seen.
        ctl_arg, ctl_env = marker("ctlarg"), marker("ctlenv")
        run(
            [node, "-e", "setTimeout(() => {}, 1500)", ctl_arg],
            env={"PATH": "/usr/bin:/bin", "LEYLINE_P5_CONTROL": ctl_env},
        )

        # --- The other session: alice, unlocked, with an item.
        p = other("login", "alice@example.com", "--raw", password=pw["alice"])
        other.session = p.stdout.strip()
        if p.returncode != 0 or not other.session:
            sys.exit(f"other login failed: {p.stderr[-300:]}")
        values = {
            "item password": marker("val"),
            "item username": marker("usr"),
            "item notes": marker("note"),
            "hidden field": marker("fld"),
        }
        item = {
            "type": 1,
            "name": "router01 admin",
            "notes": values["item notes"],
            "login": {"username": values["item username"], "password": values["item password"]},
            "fields": [{"name": "enable", "value": values["hidden field"], "type": 1}],
        }
        item_id = other.create_item(item, other.session)
        # An item whose *name* is a UUID that is not any item's id.
        decoy_name = str(uuid.uuid4())
        decoy_id = other.create_item(
            {"type": 1, "name": decoy_name, "login": {"username": "decoy", "password": marker("dec")}},
            other.session,
        )
        other("sync", session=other.session)

        # The other session also runs `bw serve`, a long-lived process.
        serve_port = free_port()
        serve = subprocess.Popen(
            [bw, "--nointeraction", "serve", "--hostname", "127.0.0.1", "--port", str(serve_port)],
            env=other.env(other.session),
            cwd=other.home,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        poller = ServePoller(serve_port, item_id, values["item password"])
        for _ in range(100):
            if poller.once():
                break
            time.sleep(0.2)
        else:
            sys.exit("bw serve did not answer")

        def other_ok() -> bool:
            got = other.get_item(item_id, other.session)
            return bool(got) and got["login"]["password"] == values["item password"]

        res.check(
            "B0",
            other_ok() and other.status(other.session) == "unlocked",
            "the other session is unlocked and reads the item, before Leyline starts",
        )

        poller.start()
        sessions: list[str] = [other.session]

        # --- Leyline's helper logs in to the same account in its own folders.
        before = tree_digest(other.appdata)
        p = ley("login", "alice@example.com", "--raw", password=pw["alice"])
        k1 = p.stdout.strip()
        sessions.append(k1)
        res.check(
            "B1",
            p.returncode == 0 and len(k1) > 40 and "\n" not in k1,
            "login with the master password through a pipe (--passwordfile /dev/fd/N) "
            "gives a session key on stdout only",
            f"rc={p.returncode}",
        )
        got = ley.get_item(item_id, k1)
        res.check(
            "B2",
            bool(got) and got["id"] == item_id and got["login"]["password"] == values["item password"],
            "Leyline reads the item by id with the session key in BW_SESSION, not an argument",
        )
        res.check(
            "B3",
            tree_digest(other.appdata) == before and other_ok(),
            "Leyline's login and read leave the other session's folder unchanged, and it still reads",
        )

        # Lock.
        before = tree_digest(other.appdata)
        p = ley("lock")
        res.check(
            "B4",
            p.returncode == 0 and ley.get_item(item_id, k1) is None and ley.status(k1) == "locked",
            "after `bw lock`, Leyline's old session key reads nothing",
        )
        res.check(
            "B5",
            tree_digest(other.appdata) == before and other_ok() and other.status(other.session) == "unlocked",
            "Leyline's lock leaves the other session unlocked, its folder unchanged",
        )

        # Wrong password, then unlock.
        before = tree_digest(other.appdata)
        p = ley("unlock", "--raw", password=pw["alice"] + "-wrong")
        res.check(
            "B6",
            p.returncode != 0 and not p.stdout.strip() and ley.status(None) == "locked",
            "unlock with a wrong password fails once, prints no key, and stays locked",
            f"rc={p.returncode}",
        )
        p = ley("unlock", "--raw", password=pw["alice"])
        k2 = p.stdout.strip()
        sessions.append(k2)
        res.check(
            "B7",
            p.returncode == 0
            and k2 != k1
            and ley.get_item(item_id, k2) is not None
            and ley.get_item(item_id, k1) is None,
            "unlock through a pipe gives a new key; the old one stays useless",
        )
        res.check(
            "B8",
            tree_digest(other.appdata) == before and other_ok(),
            "Leyline's failed and successful unlocks leave the other session unchanged",
        )

        # Lookup by id only.
        res.check("B9", ley.get_item(str(uuid.uuid4()), k2) is None, "`bw get item` with an unknown UUID fails")
        got = ley.get_item(decoy_name, k2)
        by_name = bool(got) and got.get("id") == decoy_id
        res.add(
            "B10",
            "NOTE" if by_name else "PASS",
            "`bw get item <UUID>` where no item has that id but one is *named* that UUID: "
            + (
                "bw returns the named item. Leyline must check that the returned id equals the reference"
                if by_name
                else "bw returns nothing"
            ),
        )

        # A copy of the folder taken while unlocked.
        snap = root / "leyline-appdata-copy"
        shutil.copytree(ley.appdata, snap)
        ley("lock")
        copy = Bw("copy", root, bw, node_dir, ca, appdata=snap)
        got = copy.get_item(item_id, k2)
        res.add(
            "B11",
            "NOTE",
            "a copy of Leyline's folder made while unlocked, with that session key, "
            + (
                "still reads the item after Leyline locks: the lock only removes the key from Leyline's own file"
                if got
                else "reads nothing after Leyline locks"
            ),
        )
        shutil.rmtree(snap)
        shutil.rmtree(copy.home)

        # Logout.
        before = tree_digest(other.appdata)
        p = ley("logout")
        res.check("B12", p.returncode == 0 and ley.status(None) == "unauthenticated", "Leyline's `bw logout` works")
        other("sync", session=other.session)
        res.check(
            "B13",
            other_ok() and other.status(other.session) == "unlocked",
            "after Leyline logs out, the other session still syncs and reads",
        )

        # A second account in Leyline, while the other session stays.
        p = ley("login", "bob@example.com", "--raw", password=pw["bob"])
        k3 = p.stdout.strip()
        sessions.append(k3)
        res.check(
            "B14",
            p.returncode == 0 and ley.get_item(item_id, k3) is None and other_ok(),
            "Leyline logged in as another account cannot read the other account's item, "
            "and the other session is unchanged",
        )
        ley("lock")

        poller.stop()
        res.check(
            "B15",
            poller.failed == 0 and poller.ok > 10,
            "the other session's running `bw serve` answered every request during all of the above",
            f"ok={poller.ok} failed={poller.failed}",
        )

        # --- Control: two sessions that share one folder (no separate
        # BITWARDENCLI_APPDATA_DIR). This is what a separate folder avoids.
        shared = root / "shared-appdata"
        a = Bw("shared-a", root, bw, node_dir, ca, appdata=shared)
        b = Bw("shared-b", root, bw, node_dir, ca, appdata=shared)
        a("config", "server", lab.url)
        ka = a("login", "alice@example.com", "--raw", password=pw["alice"]).stdout.strip()
        sessions.append(ka)
        kb = b("unlock", "--raw", password=pw["alice"]).stdout.strip()
        sessions.append(kb)
        a_after_unlock = a.get_item(item_id, ka) is not None
        b("lock")
        a_after_lock = a.get_item(item_id, ka) is not None
        res.check(
            "C1",
            not a_after_unlock and not a_after_lock,
            "control: with one shared folder, another unlock or a lock ends the first session",
            f"after unlock: {'reads' if a_after_unlock else 'locked'}, "
            f"after lock: {'reads' if a_after_lock else 'locked'}",
        )

        watcher.stop()

        # --- Arguments, environment, files and logs.
        secret_markers = {"master password (alice)": pw["alice"], "master password (bob)": pw["bob"], **values}
        for i, k in enumerate(s for s in sessions if s):
            secret_markers[f"session key {i + 1}"] = k

        res.check(
            "P0",
            watcher.found(ctl_arg)[0] and watcher.found(ctl_env)[1],
            "control: the watcher sees a marker in a process's arguments and in its environment",
        )
        ps_hits = [k for k, v in secret_markers.items() if watcher.found(v)[0]]
        res.check(
            "P1",
            not ps_hits,
            "no master password, session key or value in any process's arguments, as `ps -axww` shows them",
            ", ".join(ps_hits),
        )
        print(f"info: {watcher.samples} samples of ps", flush=True)
        env_hits = [k for k, v in secret_markers.items() if watcher.found(v)[1]]
        pw_env = [k for k in env_hits if k.startswith("master") or k.startswith("item") or k == "hidden field"]
        res.check(
            "P2",
            not pw_env,
            "no master password or value in the arguments or environment of this user's processes",
            ", ".join(pw_env),
        )
        key_env = [k for k in env_hits if k.startswith("session key")]
        print(
            f"info: session keys seen in a process environment: {len(key_env)} of "
            f"{len([k for k in secret_markers if k.startswith('session key')])}",
            flush=True,
        )
        res.add(
            "P3",
            "NOTE" if key_env else "NOT TESTED",
            "BW_SESSION in a bw process's environment is readable by processes of the same user (out of scope)"
            if key_env
            else "no sample caught a session key in a process environment",
        )

        file_hits = files_containing(root, secret_markers)
        leaked = {k: v for k, v in file_hits.items() if v}
        res.check(
            "F1",
            not leaked,
            "no master password, session key or value, plain or base64, in any file under the test folder",
            "; ".join(f"{k}: {', '.join(v)}" for k, v in leaked.items()),
        )
        home_files = sorted(
            str(f.relative_to(root)) for b_ in (other, ley, a, b) for f in b_.home.rglob("*") if f.is_file()
        )
        res.check(
            "F2",
            not home_files,
            "bw wrote nothing to HOME or TMPDIR: only to BITWARDENCLI_APPDATA_DIR",
            ", ".join(home_files),
        )
        appdata_files = sorted(
            {str(f.relative_to(d)) for d in (other.appdata, ley.appdata, shared) for f in d.rglob("*") if f.is_file()}
        )
        res.add("F3", "NOTE", f"files in each BITWARDENCLI_APPDATA_DIR: {', '.join(appdata_files)}")

        stderr_hits = sorted(
            {
                k
                for b_ in (other, ley, a, b)
                for (_, _, err) in b_.streams
                for k, v in secret_markers.items()
                if v in err
            }
        )
        res.check(
            "L1",
            not stderr_hits,
            "bw's stderr never contains a master password, session key or value",
            ", ".join(stderr_hits),
        )
        allowed_out = {"get item", "create item", "login alice@example.com", "login bob@example.com", "unlock --raw"}
        stray_out = sorted(
            {
                cmd
                for b_ in (other, ley, a, b)
                for (cmd, out, _) in b_.streams
                if cmd not in allowed_out and any(v in out for v in secret_markers.values())
            }
        )
        res.check(
            "L2",
            not stray_out,
            "only `get`, `create`, `login --raw` and `unlock --raw` print a secret on stdout",
            ", ".join(stray_out),
        )
        logs = lab.logs()
        log_hits = [k for k, v in secret_markers.items() if v in logs]
        res.check(
            "L3", not log_hits, "the server log has no master password, session key or value", ", ".join(log_hits)
        )
        res.add("L4", "NOT TESTED", "the system log (unified logging) and crash reports: not searched")
        res.add(
            "L5", "NOT TESTED", "whether another local user can read a bw process's environment: needs a second account"
        )
        res.add("L6", "NOT TESTED", "network connections of bw to hosts other than the test server: not observed")

        print(f"versions: {versions}", flush=True)
    finally:
        if watcher.is_alive():
            watcher.stop()
        if serve is not None:
            serve.terminate()
            try:
                serve.wait(timeout=10)
            except subprocess.TimeoutExpired:
                serve.kill()
        lab.down()
        if not args.keep:
            shutil.rmtree(root, ignore_errors=True)
        else:
            print(f"kept {root}", flush=True)

    text = "\n".join(res.lines) + "\n"
    if args.update:
        RESULTS.write_text(text)
        print(f"wrote {RESULTS.name}")
        return 0
    if not RESULTS.exists() or RESULTS.read_text() != text:
        print("results differ from results.txt", file=sys.stderr)
        return 1
    print("results match results.txt")
    return 0


if __name__ == "__main__":
    sys.exit(main())
