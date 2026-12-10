#!/usr/bin/env python3
"""Synthetic servers for scripts/ui-web.sh. Standard library only.

    web_lab.py panel <folder>               in a disposable container
    web_lab.py loopback <port file> <log>   on this Mac, 127.0.0.1 and ::1 only

panel: a synthetic web panel, served on the container's own address:

    8443  HTTPS, a self-signed certificate (a.pem) that /control/swap on
          8080 replaces with another key (a2.pem)
    8444  HTTPS, another self-signed certificate (b.pem): a port without a
          rule in Leyline, which must keep the system's checks
    8080  plain HTTP, with Basic authentication at /basic/ (the synthetic
          login in basic.txt), a download and the control endpoint
    8445  HTTPS, its own self-signed certificate (c.pem), never swapped:
          login pages for filling from a vault. The login in vault.txt
          (the synthetic KDBX fixture's entry) is the right one; /login
          shows a clear form, /unclear two password fields that neither
          says is the current password, /elsewhere a
          form that posts to another origin, /split a user name page then
          a password page, /frame-same and /frame-other a login only in a
          frame of the same origin or a sandboxed one (an opaque origin),
          and /basic/ asks for Basic authentication with the same login.
          A wrong login shows the form again. Passwords are never logged:
          a request line says only whether the login was right.

Every response closes its connection, so each request makes a new TLS
connection and Leyline checks its certificate again. Each request is
printed as one JSON line, which the test reads with `docker logs`.

loopback: stands for another program's local service. It listens on
127.0.0.1 and ::1 on one port that the system chooses, writes the port to a
file and logs every request. The test expects none: web tabs block loopback.
"""

import base64
import json
import socket
import socketserver
import ssl
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs

LOCK = threading.Lock()
OUT = sys.stdout

PAGE = """<!doctype html>
<html><head><meta charset="utf-8"><title>Leyline test panel</title></head>
<body>
<h1>Synthetic panel</h1>
<p id="where">served by the lab</p>
<input id="field" type="text" aria-label="Field">
<script>
async function probe(name, url) {
  try { const r = await fetch(url, {cache: 'no-store'}); return name + ':answered ' + r.status; }
  catch (e) { return name + ':refused'; }
}
function img(name, url) {
  return new Promise(res => {
    const i = new Image();
    i.onload = () => res(name + ':answered'); i.onerror = () => res(name + ':refused');
    setTimeout(() => res(name + ':timeout'), 5000); i.src = url;
  });
}
function frame(name, url) {
  return new Promise(res => {
    const f = document.createElement('iframe');
    f.onload = () => res(name + ':onload'); f.onerror = () => res(name + ':refused');
    setTimeout(() => res(name + ':timeout'), 5000); f.src = url; document.body.appendChild(f);
  });
}
function ws(name, url) {
  return new Promise(res => {
    try {
      const s = new WebSocket(url);
      s.onopen = () => res(name + ':answered'); s.onerror = () => res(name + ':refused');
    } catch (e) { res(name + ':refused'); }
    setTimeout(() => res(name + ':timeout'), 5000);
  });
}
async function runProbes(port, other) {
  const p = String(port);
  const results = await Promise.all([
    probe('own', '/ping'),
    probe('v4', 'http://127.0.0.1:' + p + '/r-fetch-v4'),
    probe('short', 'http://127.1:' + p + '/r-fetch-short'),
    probe('number', 'http://2130706433:' + p + '/r-fetch-number'),
    probe('localhost', 'http://localhost:' + p + '/r-fetch-localhost'),
    probe('v6', 'http://[::1]:' + p + '/r-fetch-v6'),
    probe('zero', 'http://0.0.0.0:' + p + '/r-fetch-zero'),
    probe('https-v4', 'https://127.0.0.1:' + p + '/r-fetch-https'),
    img('img', 'http://127.0.0.1:' + p + '/r-img'),
    frame('frame', 'http://127.0.0.1:' + p + '/r-frame'),
    frame('frame-localhost', 'http://localhost:' + p + '/r-frame-localhost'),
    ws('ws', 'ws://127.0.0.1:' + p + '/r-ws'),
    img('other-port', other + '/pixel'),
  ]);
  return results.join(' ');
}
</script>
</body></html>
"""


def login_form(title, action="/login/submit", extra="", pw_hint=' autocomplete="current-password"'):
    return f"""<!doctype html>
<html><head><meta charset="utf-8"><title>{title}</title></head>
<body><h1>{title}</h1>
<form id="login" method="post" action="{action}">
<label>User <input id="user" name="user" type="text" autocomplete="username"></label>
<label>Password <input id="pw" name="password" type="password"{pw_hint}></label>
{extra}<button id="go" type="submit">Log in</button>
</form>
<script>window.pageSawInput = 0; document.addEventListener('input', () => window.pageSawInput++);</script>
</body></html>
"""


LOGIN = login_form("Lab login")
# Two password fields, neither marked current-password: the planner takes
# one current-password field among several as clear, so neither has it.
UNCLEAR = login_form("Unclear login", extra='<input id="pw2" name="password2" type="password">', pw_hint="")
ELSEWHERE = login_form("Elsewhere", action="https://other.example.com/collect")
SPLIT_FIRST = """<!doctype html><html><head><meta charset="utf-8"><title>Split 1</title></head><body>
<form id="step1" method="get" action="/split/2">
<input id="user" name="user" type="text" autocomplete="username"><button id="next" type="submit">Next</button>
</form></body></html>
"""
SPLIT_SECOND = """<!doctype html><html><head><meta charset="utf-8"><title>Split 2</title></head><body>
<form id="step2" method="post" action="/login/submit">
<input name="user" type="hidden" value="ops">
<input id="pw" name="password" type="password" autocomplete="current-password">
<button id="go" type="submit">Log in</button>
</form></body></html>
"""
FRAME_SAME = """<!doctype html><html><head><meta charset="utf-8"><title>Frame</title></head><body>
<p>Top-level page without a login.</p>
<iframe id="f" src="/frame-login" width="400" height="200"></iframe>
</body></html>
"""
FRAME_OTHER = """<!doctype html><html><head><meta charset="utf-8"><title>Frame</title></head><body>
<p>Top-level page without a login.</p>
<iframe id="f" sandbox="allow-scripts allow-forms" src="/frame-login" width="400" height="200"></iframe>
</body></html>
"""
WELCOME = "<!doctype html><title>Welcome</title><p id=welcome>logged in</p>"

PIXEL = base64.b64decode("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")


def record(**fields):
    with LOCK:
        OUT.write(json.dumps(fields, sort_keys=True) + "\n")
        OUT.flush()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "lab"
    sys_version = ""

    def log_message(self, *args):
        pass

    def send(self, code, body, ctype="text/html; charset=utf-8", headers=None):
        data = body if isinstance(body, bytes) else body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        self.send_header("Cache-Control", "no-store")
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)
        self.close_connection = True

    def login_ok(self):
        length = int(self.headers.get("Content-Length") or 0)
        fields = parse_qs(self.rfile.read(length).decode("utf-8", "replace")) if length else {}
        return fields.get("user", [""])[0] == "ops" and fields.get("password", [""])[0] == self.server.lab.vault

    def do_GET(self):
        lab = self.server.lab
        role = self.server.role
        path = self.path.split("?")[0]
        if role == "login":
            self.login_page(lab, path)
            return
        record(role=role, port=self.server.server_address[1], path=path, auth="Authorization" in self.headers)
        if role == "loopback":
            self.send(200, "loopback", "text/plain", {"Access-Control-Allow-Origin": "*"})
            return
        if path == "/health":
            self.send(200, "ok", "text/plain")
        elif path in ("/", "/expected", "/index.html"):
            self.send(200, PAGE)
        elif path == "/ping":
            self.send(200, "pong", "text/plain")
        elif path == "/pixel":
            self.send(200, PIXEL, "image/gif")
        elif path == "/download":
            self.send(200, "synthetic file\n", "text/plain", {"Content-Disposition": 'attachment; filename="lab.txt"'})
        elif path.startswith("/basic/"):
            if self.headers.get("Authorization") == lab.basic:
                self.send(200, "<!doctype html><title>Basic</title><p id=ok>basic ok</p>")
            else:
                challenge = {"WWW-Authenticate": 'Basic realm="Lab area"'}
                self.send(401, "<!doctype html><title>401</title>login needed", headers=challenge)
        elif path == "/control/swap" and role == "http":
            lab.swap()
            self.send(200, "swapped", "text/plain")
        else:
            self.send(404, "not found", "text/plain")

    do_POST = do_GET

    def login_page(self, lab, path):
        port = self.server.server_address[1]
        if path == "/login/submit":
            ok = self.command == "POST" and self.login_ok()
            record(role="login", port=port, path=path, login=ok)
            self.send(200, WELCOME if ok else LOGIN)
            return
        record(role="login", port=port, path=path, auth="Authorization" in self.headers)
        pages = {
            "/login": LOGIN,
            "/unclear": UNCLEAR,
            "/elsewhere": ELSEWHERE,
            "/split": SPLIT_FIRST,
            "/split/2": SPLIT_SECOND,
            "/frame-same": FRAME_SAME,
            "/frame-other": FRAME_OTHER,
            "/frame-login": LOGIN,
        }
        if path in pages:
            self.send(200, pages[path])
        elif path.startswith("/basic/"):
            if self.headers.get("Authorization") == lab.vault_basic:
                self.send(200, "<!doctype html><title>Basic</title><p id=ok>basic ok</p>")
            else:
                challenge = {"WWW-Authenticate": 'Basic realm="Vault area"'}
                self.send(401, "<!doctype html><title>401</title>login needed", headers=challenge)
        else:
            self.send(404, "not found", "text/plain")


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address, role, lab, family=socket.AF_INET):
        self.address_family = family
        self.role = role
        self.lab = lab
        super().__init__(address, Handler)

    def server_bind(self):
        # HTTPServer.server_bind names the server with socket.getfqdn, a
        # reverse lookup of the address. On a Mac whose resolver answers
        # reverse lookups of 127.0.0.1 slowly (35 s for gethostbyaddr and
        # getnameinfo on 2026-12-10, while dig and dscacheutil answered at
        # once) the loopback server missed the loop's start-up wait. The
        # name only goes into CGI variables, which nothing here uses.
        socketserver.TCPServer.server_bind(self)
        self.server_name = "localhost"
        self.server_port = self.socket.getsockname()[1]


class TLSServer(Server):
    def __init__(self, address, role, lab, context):
        self.context = context
        super().__init__(address, role, lab)

    def get_request(self):
        sock, addr = super().get_request()
        try:
            return self.context.wrap_socket(sock, server_side=True), addr
        except (ssl.SSLError, OSError) as e:
            record(role=self.role, port=self.server_address[1], tls_failed=type(e).__name__)
            sock.close()
            raise


class Lab:
    def __init__(self, folder):
        self.folder = folder
        with open(f"{folder}/basic.txt") as f:
            self.basic = "Basic " + base64.b64encode(f.read().strip().encode()).decode()
        self.a = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.a.load_cert_chain(f"{folder}/a.pem", f"{folder}/a.key")
        self.b = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.b.load_cert_chain(f"{folder}/b.pem", f"{folder}/b.key")
        self.c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.c.load_cert_chain(f"{folder}/c.pem", f"{folder}/c.key")
        with open(f"{folder}/vault.txt") as f:
            self.vault = f.read().strip()
        self.vault_basic = "Basic " + base64.b64encode(f"ops:{self.vault}".encode()).decode()

    def swap(self):
        # New handshakes use the other key; open connections keep theirs.
        self.a.load_cert_chain(f"{self.folder}/a2.pem", f"{self.folder}/a2.key")
        record(role="control", swapped=True)


def serve(servers):
    for s in servers:
        threading.Thread(target=s.serve_forever, daemon=True).start()
    threading.Event().wait()


def main():
    global OUT
    if len(sys.argv) >= 3 and sys.argv[1] == "panel":
        lab = Lab(sys.argv[2])
        # The container's own address only; no port is published to the host.
        own = socket.gethostbyname(socket.gethostname())
        serve(
            [
                TLSServer((own, 8443), "https", lab, lab.a),
                TLSServer((own, 8444), "other", lab, lab.b),
                TLSServer((own, 8445), "login", lab, lab.c),
                Server((own, 8080), "http", lab),
            ]
        )
    elif len(sys.argv) >= 4 and sys.argv[1] == "loopback":
        with open(sys.argv[3], "a", buffering=1) as out:
            OUT = out
            v4 = Server(("127.0.0.1", 0), "loopback", None)
            port = v4.server_address[1]
            v6 = Server(("::1", port), "loopback", None, socket.AF_INET6)
            with open(sys.argv[2], "w") as f:
                f.write(str(port))
            serve([v4, v6])
    else:
        print(__doc__, file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
