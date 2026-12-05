//! A synthetic vault helper for the FFI's tests.

use std::os::unix::fs::PermissionsExt;
use std::path::Path;

/// It speaks the helper protocol, unlocks with any password, reports every
/// item as readable for `ops`, finds the logins fixture's Vaultwarden items
/// `ops` (…a1) and `root` (…a4) for any search, reads
/// `vault-synthetic-not-a-secret`, and
/// appends each request's operation, as JSON, to `requests.log` next to
/// itself. Python 3 is found on the helper's own `PATH`, `/usr/bin:/bin`.
const SCRIPT: &str = r#"#!/usr/bin/env python3
import json, os, struct, sys
r, w = sys.stdin.buffer, sys.stdout.buffer
log = os.path.join(os.path.dirname(os.path.abspath(__file__)), "requests.log")
def frame():
    head = r.read(5)
    if len(head) < 5:
        sys.exit(0)
    return head[0], r.read(struct.unpack(">I", head[1:])[0])
def send(kind, body):
    w.write(bytes([kind]) + struct.pack(">I", len(body)) + body)
    w.flush()
while True:
    kind, body = frame()
    request = json.loads(body)
    op = request["op"]
    with open(log, "a") as f:
        f.write(json.dumps(op) + "\n")
    if op["op"] in ("kdbx-open", "bw-login", "bw-unlock"):
        frame()
    outcome = {"outcome": "done"}
    if op["op"] == "bw-status":
        outcome = {"outcome": "status", "status": "locked"}
    elif op["op"] == "state":
        outcome = {"outcome": "state", "state": {"state": "ok", "user": "ops"}}
    elif op["op"] == "search":
        outcome = {"outcome": "items", "items": [
            {"id": "33333333-3333-4333-8333-3333333333" + end, "title": title, "user": title,
             "urls": [], "deleted": False, "secret_fields": ["password"]}
            for end, title in (("a1", "ops"), ("a4", "root"))]}
    elif op["op"] == "read":
        outcome = {"outcome": "value"}
    answer = {"id": request["id"], "reference": op.get("reference"), "outcome": outcome}
    send(1, json.dumps(answer).encode())
    if op["op"] == "read":
        send(2, b"vault-synthetic-not-a-secret")
"#;

/// Writes the helper into `dir` and returns its path.
pub fn fake_vault_helper(dir: &Path) -> String {
    let path = dir.join("fake-vault-helper");
    std::fs::write(&path, SCRIPT).expect("write");
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o700)).expect("chmod");
    path.to_string_lossy().into_owned()
}

/// The operations the helper in `dir` was asked for, one JSON line each,
/// in order.
#[allow(dead_code, reason = "not every test file reads them")]
pub fn requests(dir: &Path) -> Vec<String> {
    std::fs::read_to_string(dir.join("requests.log"))
        .unwrap_or_default()
        .lines()
        .map(str::to_owned)
        .collect()
}
