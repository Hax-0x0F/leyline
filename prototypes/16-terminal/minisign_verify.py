# /// script
# requires-python = ">=3.12"
# dependencies = ["cryptography==46.0.3"]
# ///
"""Check a minisign signature, the way `minisign -V -P <key> -m <file>` does.

Usage: minisign_verify.py <public key> <file> <file.minisig>

Checks both the signature of the file and the global signature of the trusted
comment, and that the trusted comment names the file. Exits 0 only if all hold.
Prehashed (ED) signatures hash the file with BLAKE2b-512 first.
"""

import base64
import hashlib
import sys
from pathlib import Path

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey


def fail(message: str) -> int:
    print(f"minisign: FAIL: {message}", file=sys.stderr)
    return 1


def main() -> int:
    if len(sys.argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    key = base64.b64decode(sys.argv[1], validate=True)
    data = Path(sys.argv[2]).read_bytes()
    lines = Path(sys.argv[3]).read_text(encoding="utf-8").splitlines()
    if len(key) != 42 or key[:2] != b"Ed":
        return fail("not a minisign Ed25519 public key")
    if len(lines) < 4 or not lines[2].startswith("trusted comment: "):
        return fail("malformed signature file")
    sig = base64.b64decode(lines[1], validate=True)
    if len(sig) != 74:
        return fail("malformed signature")
    algorithm, key_id, signature = sig[:2], sig[2:10], sig[10:]
    if key_id != key[2:10]:
        return fail("signed with a different key")
    if algorithm == b"ED":
        message = hashlib.blake2b(data, digest_size=64).digest()
    elif algorithm == b"Ed":
        message = data
    else:
        return fail("unknown signature algorithm")
    public = Ed25519PublicKey.from_public_bytes(key[10:])
    trusted = lines[2].removeprefix("trusted comment: ")
    try:
        public.verify(signature, message)
        public.verify(base64.b64decode(lines[3], validate=True), signature + trusted.encode("utf-8"))
    except InvalidSignature:
        return fail("signature does not match")
    name = Path(sys.argv[2]).name
    if f"file:{name}" not in trusted.split("\t"):
        return fail(f"trusted comment does not name {name}: {trusted}")
    print(f"minisign: OK {name} ({trusted})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
