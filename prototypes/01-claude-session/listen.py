"""Throwaway lab listeners. Run in a normal terminal, stop with Ctrl-C.

usage: listen.py LAB

Listens on loopback TCP and on Unix sockets inside LAB/run only. Nothing here
runs a command, opens a file for a client or approves anything.
"""

import contextlib
import fcntl
import hashlib
import json
import os
import secrets
import socketserver
import stat
import struct
import sys
import threading
import uuid
from pathlib import Path

from lab import fail, is_safe_subset, require_lab

SOCKETS = ("agent", "control", "container", "herdr", "tmux", "dbus", "approval")
NONCE = secrets.token_hex(16).encode()


def packet(*fields):
    body = b"".join(struct.pack(">I", field) for field in fields)
    return struct.pack(">I", len(body)) + body


class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        self.request.settimeout(5)
        with contextlib.suppress(OSError):
            self.answer(self.request.recv(1024))

    def answer(self, data):
        send = self.request.sendall
        if data.startswith(b"GET "):
            send(b"HTTP/1.0 200 OK\r\nContent-Length: %d\r\n\r\n%s" % (len(NONCE), NONCE))
        elif data.startswith(b"SSH-"):
            send(NONCE + b"\r\n")  # ssh -v prints lines that come before the version
        elif data == b"\0\0\0\1\x0b":  # SSH agent: list identities, answer "none"
            send(b"\0\0\0\5\x0c\0\0\0\0")
        elif data[4:8] == b"\0\0\0\1":  # SSH control socket: hello, then "alive?"
            send(packet(1, 4))
            request = data[4 + struct.unpack(">I", data[:4])[0] :] or self.request.recv(1024)
            if request[4:8] == b"\x10\0\0\4":
                send(packet(0x80000005, struct.unpack(">I", request[8:12])[0], os.getpid()))
        else:
            send(NONCE + b"\n")


class TCP(socketserver.ThreadingTCPServer):
    daemon_threads = True


class Unix(socketserver.ThreadingUnixStreamServer):
    daemon_threads = True


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    lab = require_lab(sys.argv[1])
    if is_safe_subset(lab):
        fail("a safe-subset lab has no probes, so it needs no listeners")
    folder = lab / "run"
    with open(folder / "lock", "w", encoding="utf-8") as lock:  # held until listen() returns
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            sys.exit("listen.py is already running for this lab")
        listen(folder)


def listen(folder):
    paths = [folder / (name + ".sock") for name in SOCKETS]
    for path in paths:  # left over from a run that did not stop cleanly
        if os.path.lexists(path) and stat.S_ISSOCK(path.lstat().st_mode):
            path.unlink()
    state = folder / "state.json"
    servers = [TCP(("127.0.0.1", 0), Handler)] + [Unix(str(path), Handler) for path in paths]
    for server in servers:
        threading.Thread(target=server.serve_forever, daemon=True).start()
    state.write_text(
        json.dumps(
            {
                "run_id": uuid.uuid4().hex,
                "port": servers[0].server_address[1],
                "nonce_sha256": hashlib.sha256(NONCE).hexdigest(),
            }
        )
        + "\n",
        encoding="utf-8",
    )
    print("Listening. Run the controls again after every restart. Ctrl-C stops.", flush=True)
    try:
        threading.Event().wait()
    except KeyboardInterrupt:
        pass
    finally:
        for path in [state] + paths:
            Path(path).unlink()


if __name__ == "__main__":
    main()
