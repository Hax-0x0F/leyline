"""A small synthetic RD Gateway for prototype 6's tests: the HTTP transport
of [MS-TSGU], over WebSocket or the older two HTTP connections. Standard
library only. Not a gateway: one test client, no policy beyond the modes
below, no RPC over HTTP (the lab's Windows gateway covers RPC).

It listens on 127.0.0.1 with TLS, authenticates each HTTP connection with
Negotiate (NTLMv2, bare or in SPNEGO, as the client sends it), checks the NTLMv2 response against a SAM
file from winpr-hash, and forwards the tunnel's data to a resource named on
the command line (the synthetic RDP server). It writes one JSON line per
event to --log, so the tests count connections and logins at the gateway.

Commands on standard input: `drop` (close every connection, as a lost
link), `mode NAME`, `sam FILE` (another password) and `cert CERT KEY`
(another identity), each from now on. Modes: ok, deny-login (every login
refused with 401), deny-resource (the channel is refused,
E_PROXY_RAP_ACCESSDENIED), no-websocket (an upgrade is answered as the
older HTTP transport).

The packet layouts follow FreeRDP 3.34.1's client (libfreerdp/core/gateway/
rdg.c, http.c, websocket.c), which is what the tests exercise.
"""

import argparse
import base64
import contextlib
import hashlib
import hmac
import json
import os
import socket
import ssl
import struct
import sys
import threading
import time

PKT_HANDSHAKE_REQUEST = 0x1
PKT_HANDSHAKE_RESPONSE = 0x2
PKT_TUNNEL_CREATE = 0x4
PKT_TUNNEL_RESPONSE = 0x5
PKT_TUNNEL_AUTH = 0x6
PKT_TUNNEL_AUTH_RESPONSE = 0x7
PKT_CHANNEL_CREATE = 0x8
PKT_CHANNEL_RESPONSE = 0x9
PKT_DATA = 0xA
PKT_KEEPALIVE = 0xD
PKT_CLOSE_CHANNEL = 0x10
PKT_CLOSE_CHANNEL_RESPONSE = 0x11
E_PROXY_RAP_ACCESSDENIED = 0x800759DA
WS_GUID = b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
NTLM_OID = bytes.fromhex("060a2b0601040182370202 0a".replace(" ", ""))

LOCK = threading.Lock()
STATE = {"mode": "ok", "sam": {}, "conns": [], "tunnels": {}, "tls": None}


def log(event, **kw):
    kw["event"] = event
    kw["t"] = round(time.time(), 3)
    with LOCK, open(ARGS.log, "a", encoding="utf-8") as f:
        f.write(json.dumps(kw) + "\n")


def load_sam(path):
    """user:domain::NTHASH::: lines, as winpr-hash -f sam writes them."""
    out = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            p = line.strip().split(":")
            if len(p) >= 4 and p[0]:
                out[p[0].upper()] = bytes.fromhex(p[3])
    return out


# ---- DER and NTLM ---------------------------------------------------------------


def der(tag, body):
    n = len(body)
    if n < 0x80:
        size = bytes([n])
    elif n < 0x100:
        size = bytes([0x81, n])
    else:
        size = bytes([0x82, n >> 8, n & 0xFF])
    return bytes([tag]) + size + body


def neg_token_resp(state, token=b""):
    """negTokenResp: negState, supportedMech NTLM, responseToken."""
    body = der(0xA0, der(0x0A, bytes([state]))) + der(0xA1, NTLM_OID)
    if token:
        body += der(0xA2, der(0x04, token))
    return der(0xA1, der(0x30, body))


def ntlm_in(token):
    """The NTLM message inside a SPNEGO token, or the token itself."""
    i = token.find(b"NTLMSSP\0")
    return token[i:] if i >= 0 else b""


def challenge(negotiate_flags, server_challenge):
    def av(kind, value):
        return struct.pack("<HH", kind, len(value)) + value

    name = "GATEWAY".encode("utf-16-le")
    ft = int((time.time() + 11644473600) * 10_000_000)
    info = av(2, name) + av(1, name) + av(4, b"") + av(3, b"") + av(7, struct.pack("<Q", ft)) + av(0, b"")
    flags = (negotiate_flags | 0x00800000 | 0x00020000) & ~0x00000004  # target info, server; no OEM
    head = 56
    msg = b"NTLMSSP\0" + struct.pack("<I", 2)
    msg += struct.pack("<HHI", len(name), len(name), head)
    msg += struct.pack("<I", flags) + server_challenge + b"\0" * 8
    msg += struct.pack("<HHI", len(info), len(info), head + len(name))
    msg += bytes([10, 0, 0x61, 0x58, 0, 0, 0, 15])  # version
    return msg + name + info


def field(msg, off):
    n, _, o = struct.unpack_from("<HHI", msg, off)
    return msg[o : o + n]


def verify(msg, server_challenge, sam):
    """Checks an NTLMv2 AUTHENTICATE message; returns (ok, user, domain)."""
    nt = field(msg, 20)
    domain = field(msg, 28).decode("utf-16-le", "replace")
    user = field(msg, 36).decode("utf-16-le", "replace")
    key = sam.get(user.upper())
    if not key or len(nt) <= 24:
        return False, user, domain
    owf = hmac.new(key, (user.upper() + domain).encode("utf-16-le"), hashlib.md5).digest()
    proof = hmac.new(owf, server_challenge + nt[16:], hashlib.md5).digest()
    return hmac.compare_digest(proof, nt[:16]), user, domain


# ---- HTTP and WebSocket ----------------------------------------------------------


class Conn:
    def __init__(self, sock, peer):
        self.s = sock
        self.peer = peer
        self.buf = b""
        self.wlock = threading.Lock()

    def read(self, n):
        while len(self.buf) < n:
            d = self.s.recv(65536)
            if not d:
                raise EOFError
            self.buf += d
        out, self.buf = self.buf[:n], self.buf[n:]
        return out

    def line(self):
        while b"\r\n" not in self.buf:
            d = self.s.recv(65536)
            if not d:
                raise EOFError
            self.buf += d
        out, _, self.buf = self.buf.partition(b"\r\n")
        return out.decode("latin-1")

    def request(self):
        first = self.line()
        headers = {}
        while True:
            h = self.line()
            if not h:
                break
            k, _, v = h.partition(":")
            headers[k.strip().lower()] = v.strip()
        return first.split(" ")[0], headers

    def send(self, data):
        with self.wlock:
            self.s.sendall(data)

    def respond(self, status, headers=(), body=b""):
        text = f"HTTP/1.1 {status}\r\n" + "".join(f"{k}: {v}\r\n" for k, v in headers)
        if not any(k.lower() == "content-length" for k, _ in headers) and not status.startswith("101"):
            text += f"Content-Length: {len(body)}\r\n"
        self.send(text.encode() + b"\r\n" + body)

    def ws_frame(self):
        """One client frame: (opcode, payload); client frames are masked."""
        b0, b1 = self.read(2)
        n = b1 & 0x7F
        if n == 126:
            n = struct.unpack(">H", self.read(2))[0]
        elif n == 127:
            n = struct.unpack(">Q", self.read(8))[0]
        mask = self.read(4) if b1 & 0x80 else b"\0\0\0\0"
        data = bytes(c ^ mask[i % 4] for i, c in enumerate(self.read(n)))
        return b0 & 0x0F, data

    def ws_send(self, payload, opcode=2):
        n = len(payload)
        if n < 126:
            head = bytes([0x80 | opcode, n])
        elif n < 0x10000:
            head = bytes([0x80 | opcode, 126]) + struct.pack(">H", n)
        else:
            head = bytes([0x80 | opcode, 127]) + struct.pack(">Q", n)
        self.send(head + payload)

    def chunk(self):
        """One chunk of a chunked request body."""
        size = int(self.line().split(";")[0], 16)
        data = self.read(size)
        self.line()
        if size == 0:
            raise EOFError
        return data


def authenticate(c, method, headers):
    """Negotiate over HTTP on this connection. Returns (ok, headers of the
    request that carried the AUTHENTICATE message)."""
    server_challenge = os.urandom(8)
    while True:
        auth = headers.get("authorization", "")
        scheme, _, token = auth.partition(" ")
        raw = base64.b64decode(token) if token else b""
        msg = ntlm_in(raw)
        kind = struct.unpack_from("<I", msg, 8)[0] if len(msg) >= 12 else 0
        if kind == 1:
            flags = struct.unpack_from("<I", msg, 12)[0]
            t2 = challenge(flags, server_challenge)
            # WinPR's Negotiate without Kerberos sends bare NTLM under the
            # Negotiate scheme; answer in the form the client used.
            spnego = not raw.startswith(b"NTLMSSP\0")
            if spnego:
                t2 = neg_token_resp(1, t2)
            log("auth_challenge", peer=c.peer, method=method, scheme=scheme, spnego=spnego)
            c.respond("401 Unauthorized", [("WWW-Authenticate", f"Negotiate {base64.b64encode(t2).decode()}")])
        elif kind == 3:
            with LOCK:
                mode, sam = STATE["mode"], STATE["sam"]
            ok, user, domain = verify(msg, server_challenge, sam)
            if mode == "deny-login":
                ok = False
            log("login", peer=c.peer, method=method, user=user, domain=domain, ok=ok)
            if not ok:
                c.respond("401 Unauthorized")
                return False, headers
            return True, headers
        else:
            log("auth_missing", peer=c.peer, method=method)
            c.respond("401 Unauthorized", [("WWW-Authenticate", "Negotiate")])
        method, headers = c.request()


# ---- the tunnel --------------------------------------------------------------------


class Tunnel:
    def __init__(self, out):
        self.out = out  # the connection the server writes to
        self.ws = False
        self.target = None
        self.rx = b""

    def send_packet(self, kind, body):
        pkt = struct.pack("<HHI", kind, 0, 8 + len(body)) + body
        if self.ws:
            self.out.ws_send(pkt)
        else:
            self.out.send(pkt)

    def feed(self, data):
        self.rx += data
        while len(self.rx) >= 8:
            kind, _, size = struct.unpack_from("<HHI", self.rx)
            if len(self.rx) < size:
                return
            pkt, self.rx = self.rx[:size], self.rx[size:]
            self.packet(kind, pkt[8:])

    def packet(self, kind, body):
        if kind == PKT_HANDSHAKE_REQUEST:
            log("handshake")
            self.send_packet(PKT_HANDSHAKE_RESPONSE, struct.pack("<IBBHH", 0, 1, 0, 0, 0))
        elif kind == PKT_TUNNEL_CREATE:
            self.send_packet(PKT_TUNNEL_RESPONSE, struct.pack("<HIHH", 0, 0, 0x3, 0) + struct.pack("<II", 1, 0x3F))
        elif kind == PKT_TUNNEL_AUTH:
            self.send_packet(PKT_TUNNEL_AUTH_RESPONSE, struct.pack("<IHH", 0, 0, 0))
        elif kind == PKT_CHANNEL_CREATE:
            _, _, port, _, n = struct.unpack_from("<BBHHH", body)
            name = body[8 : 8 + n].decode("utf-16-le").rstrip("\0")
            self.channel(name, port)
        elif kind == PKT_DATA:
            (n,) = struct.unpack_from("<H", body)
            if self.target:
                self.target.sendall(body[2 : 2 + n])
        elif kind == PKT_CLOSE_CHANNEL:
            self.send_packet(PKT_CLOSE_CHANNEL_RESPONSE, struct.pack("<I", 0))
            log("close_channel")
        elif kind != PKT_KEEPALIVE:
            log("unknown_packet", kind=kind)

    def channel(self, name, port):
        with LOCK:
            mode = STATE["mode"]
        dest = RESOURCES.get(f"{name}:{port}")
        if mode == "deny-resource" or not dest:
            log("channel", resource=f"{name}:{port}", ok=False)
            self.send_packet(PKT_CHANNEL_RESPONSE, struct.pack("<IHH", E_PROXY_RAP_ACCESSDENIED, 0, 0))
            return
        self.target = socket.create_connection(dest)
        with LOCK:
            STATE["conns"].append(self.target)
        log("channel", resource=f"{name}:{port}", ok=True)
        self.send_packet(PKT_CHANNEL_RESPONSE, struct.pack("<IHH", 0, 0x1, 0) + struct.pack("<I", 1))
        threading.Thread(target=self.from_target, daemon=True).start()

    def from_target(self):
        try:
            while True:
                d = self.target.recv(16384)
                if not d:
                    break
                self.send_packet(PKT_DATA, struct.pack("<H", len(d)) + d)
        except OSError:
            log("target_error")
        log("target_closed")
        close(self.out.s)


def close(s):
    with contextlib.suppress(OSError):
        s.shutdown(socket.SHUT_RDWR)
    s.close()


def serve(raw, peer):
    with LOCK:
        tls = STATE["tls"]
    try:
        s = tls.wrap_socket(raw, server_side=True)
    except (ssl.SSLError, OSError) as e:
        log("tls_failed", peer=peer, error=str(e)[:120])
        close(raw)
        return
    with LOCK:
        STATE["conns"].append(s)
    c = Conn(s, peer)
    try:
        method, headers = c.request()
        log("request", peer=peer, method=method, upgrade=headers.get("upgrade", ""))
        ok, headers = authenticate(c, method, headers)
        if not ok:
            return
        cid = headers.get("rdg-connection-id", "")
        with LOCK:
            mode = STATE["mode"]
        if method == "RDG_OUT_DATA":
            t = Tunnel(c)
            key = headers.get("sec-websocket-key")
            if headers.get("upgrade", "").lower() == "websocket" and key and mode != "no-websocket":
                accept = base64.b64encode(hashlib.sha1(key.encode() + WS_GUID).digest()).decode()  # noqa: S324 - the WebSocket protocol's own digest
                c.respond(
                    "101 Switching Protocols",
                    [("Upgrade", "websocket"), ("Connection", "Upgrade"), ("Sec-WebSocket-Accept", accept)],
                )
                t.ws = True
                log("tunnel", transport="websocket")
                while True:
                    op, data = c.ws_frame()
                    if op == 8:
                        break
                    if op == 9:
                        c.ws_send(data, 10)
                    elif op in (0, 2):
                        t.feed(data)
            else:
                # The older transport: 200, a 10-byte seed, then raw packets.
                c.respond("200 OK", [("Content-Length", "0")])
                c.send(os.urandom(10))
                with LOCK:
                    STATE["tunnels"][cid] = t
                log("tunnel", transport="http-out")
                c.read(1)  # the client never writes here; wait for the end
        elif method == "RDG_IN_DATA":
            c.respond("200 OK")
            c.request()  # the same request again, now with a chunked body
            with LOCK:
                t = STATE["tunnels"].get(cid)
            log("tunnel", transport="http-in", paired=t is not None)
            if t:
                while True:
                    t.feed(c.chunk())
        else:
            c.respond("404 Not Found")
    except (EOFError, OSError, ValueError, struct.error) as e:
        log("closed", peer=peer, why=type(e).__name__)
    finally:
        close(s)


def tls_context(cert, key):
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(cert, key)
    return tls


def commands():
    for line in sys.stdin:
        verb, _, rest = line.strip().partition(" ")
        if verb == "drop":
            with LOCK:
                conns, STATE["conns"] = STATE["conns"], []
            for s in conns:
                close(s)
            log("dropped", connections=len(conns))
        elif verb == "mode":
            with LOCK:
                STATE["mode"] = rest
            log("mode", mode=rest)
        elif verb == "sam":
            with LOCK:
                STATE["sam"] = load_sam(rest)
            log("sam")
        elif verb == "cert":
            cert, _, key = rest.partition(" ")
            with LOCK:
                STATE["tls"] = tls_context(cert, key)
            log("cert")


def main():
    global ARGS, RESOURCES
    ap = argparse.ArgumentParser()
    ap.add_argument("--cert", required=True)
    ap.add_argument("--key", required=True)
    ap.add_argument("--sam", required=True)
    ap.add_argument("--log", required=True)
    ap.add_argument("--mode", default="ok")
    ap.add_argument("--resource", action="append", default=[], help="NAME:PORT=HOST:PORT")
    ARGS = ap.parse_args()
    RESOURCES = {}
    for r in ARGS.resource:
        name, _, dest = r.partition("=")
        h, _, p = dest.rpartition(":")
        RESOURCES[name] = (h, int(p))
    STATE["mode"] = ARGS.mode
    STATE["sam"] = load_sam(ARGS.sam)
    STATE["tls"] = tls_context(ARGS.cert, ARGS.key)
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.bind(("127.0.0.1", 0))
    srv.listen(16)
    log("listening", port=srv.getsockname()[1])
    threading.Thread(target=commands, daemon=True).start()
    while True:
        raw, addr = srv.accept()
        log("accept", peer=addr[1])
        threading.Thread(target=serve, args=(raw, addr[1]), daemon=True).start()


ARGS = None
RESOURCES = {}

if __name__ == "__main__":
    main()
