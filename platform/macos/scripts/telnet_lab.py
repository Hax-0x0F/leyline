#!/usr/bin/env python3
"""A synthetic Telnet server for scripts/ui-terminal.sh. Standard library only.

    telnet_lab.py <login file> [port]

It runs in a disposable container and listens only on the container's own
address (default port 2323). Each connection gets:

    IAC WILL ECHO, IAC WILL SUPPRESS-GO-AHEAD, IAC DO NAWS, IAC DO
    TERMINAL-TYPE, IAC DO NEW-ENVIRON (39, which the client must refuse),
    then IAC SB TERMINAL-TYPE SEND IAC SE once the client agrees,
    a "login: " prompt that the server echoes, and a "Password: " prompt
    that it does not echo. The synthetic login is in the login file as
    user:password. After a good login, a prompt "lab$ " takes:

    size    prints "size <rows> <cols>" from the last NAWS
    ttype   prints "ttype <terminal type>"
    exit    closes the connection

Every event is printed as one JSON line, which the test reads with
`docker logs`. The password is never printed: only whether it matched.
"""

import json
import socket
import sys
import threading

IAC, DONT, DO, WONT, WILL, SB, SE = 255, 254, 253, 252, 251, 250, 240
ECHO, SGA, TTYPE, NAWS, NEW_ENVIRON = 1, 3, 24, 31, 39
LOCK = threading.Lock()


def log(**event):
    with LOCK:
        print(json.dumps(event), flush=True)


class Session:
    def __init__(self, conn, login):
        self.conn = conn
        self.login = login
        self.pending = b""
        self.size = None
        self.ttype = None

    def send(self, data):
        self.conn.sendall(data)

    def byte(self):
        """The next data byte, handling commands on the way; None at the end."""
        while True:
            if not self.pending:
                chunk = self.conn.recv(4096)
                if not chunk:
                    return None
                self.pending = chunk
            b, self.pending = self.pending[0], self.pending[1:]
            if b != IAC:
                return b
            cmd = self.next_raw()
            if cmd == IAC:
                return IAC
            if cmd in (WILL, WONT, DO, DONT):
                opt = self.next_raw()
                name = {WILL: "WILL", WONT: "WONT", DO: "DO", DONT: "DONT"}[cmd]
                log(event="negotiation", verb=name, option=opt)
                if cmd == WILL and opt == TTYPE:
                    self.send(bytes([IAC, SB, TTYPE, 1, IAC, SE]))
            elif cmd == SB:
                sub = bytearray()
                while True:
                    c = self.next_raw()
                    if c == IAC:
                        d = self.next_raw()
                        if d == SE:
                            break
                        sub.append(d)
                    else:
                        sub.append(c)
                if sub[:1] == bytes([NAWS]) and len(sub) == 5:
                    self.size = (sub[1] * 256 + sub[2], sub[3] * 256 + sub[4])
                    log(event="naws", cols=self.size[0], rows=self.size[1])
                elif sub[:2] == bytes([TTYPE, 0]):
                    self.ttype = sub[2:].decode("ascii", "replace")
                    log(event="ttype", value=self.ttype)

    def next_raw(self):
        while not self.pending:
            chunk = self.conn.recv(4096)
            if not chunk:
                raise ConnectionError
            self.pending = chunk
        b, self.pending = self.pending[0], self.pending[1:]
        return b

    def line(self, echo):
        out = bytearray()
        while True:
            b = self.byte()
            if b is None:
                raise ConnectionError
            if b in (0, 10) and not out:
                continue  # the NUL or LF after a CR
            if b == 13:
                if echo:
                    self.send(b"\r\n")
                return out.decode("utf-8", "replace")
            if b in (8, 127):
                if out:
                    out.pop()
                    if echo:
                        self.send(b"\b \b")
                continue
            out.append(b)
            if echo:
                self.send(bytes([b]))

    def run(self):
        self.send(bytes([IAC, WILL, ECHO, IAC, WILL, SGA, IAC, DO, NAWS, IAC, DO, TTYPE, IAC, DO, NEW_ENVIRON]))
        self.send(b"Synthetic Telnet lab\r\n")
        user_ok = False
        for _ in range(3):
            self.send(b"login: ")
            user = self.line(echo=True)
            self.send(b"Password: ")
            password = self.line(echo=False)
            self.send(b"\r\n")
            user_ok = f"{user}:{password}" == self.login
            log(event="login", user=user, accepted=user_ok)
            if user_ok:
                break
            self.send(b"Login incorrect\r\n")
        if not user_ok:
            return
        self.send(f"Welcome {user}\r\n".encode())
        while True:
            self.send(b"lab$ ")
            command = self.line(echo=True).strip()
            log(event="command", value=command)
            if command == "size":
                rows, cols = (self.size[1], self.size[0]) if self.size else (0, 0)
                self.send(f"size {rows} {cols}\r\n".encode())
            elif command == "ttype":
                self.send(f"ttype {self.ttype}\r\n".encode())
            elif command == "exit":
                return
            elif command:
                self.send(b"unknown\r\n")


def serve(conn, peer, login):
    log(event="connected", peer=peer[0])
    try:
        Session(conn, login).run()
    except (ConnectionError, OSError):
        pass
    finally:
        conn.close()
        log(event="closed")


def main():
    with open(sys.argv[1], encoding="utf-8") as f:
        login = f.read().strip()
    port = int(sys.argv[2]) if len(sys.argv) > 2 else 2323
    # The container's own address only; no port is published to the host.
    own = socket.gethostbyname(socket.gethostname())
    server = socket.create_server((own, port))
    log(event="listening", port=port)
    while True:
        conn, peer = server.accept()
        threading.Thread(target=serve, args=(conn, peer, login), daemon=True).start()


if __name__ == "__main__":
    main()
