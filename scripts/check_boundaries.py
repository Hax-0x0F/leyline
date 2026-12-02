# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Check that no crate that serves Claude can reach a secret value (ADR 0004).

Secret values live in `leyline-sealed`, and are read by `leyline-vault`, the
vault helper and its channel (`leyline-vault-protocol`, `leyline-helpers`,
`leyline-vault-helper`), and by `leyline-core` with its `vault` feature.
A crate that serves Claude, whose name starts with `leyline-gateway` or
`leyline-hub`, must depend on none of them, directly or not, and must not
turn on `leyline-core/vault`.

Each such crate is checked on its own, with `cargo tree -p <crate>`, so
features that other workspace members turn on cannot hide a use, and is
built alone with `cargo check -p <crate>`. Until such crates exist, the
check says so and passes.
"""

import json
import subprocess
import sys
from pathlib import Path

CORE = Path(__file__).resolve().parent.parent / "core"
SERVES_CLAUDE = ("leyline-gateway", "leyline-hub")
FORBIDDEN = {
    "leyline-sealed",
    "leyline-vault",
    "leyline-vault-protocol",
    "leyline-helpers",
    "leyline-vault-helper",
}


def serves_claude(name: str) -> bool:
    return name.startswith(SERVES_CLAUDE)


def violations(crate: str, tree: str) -> list[str]:
    """Problems in `cargo tree -p <crate> -e normal,build --prefix none
    -f '{p}|{f}'` output: a forbidden crate, or leyline-core with `vault`."""
    found = []
    for line in tree.splitlines():
        package, _, features = line.partition("|")
        name = package.split(" ")[0]
        if name in FORBIDDEN:
            found.append(f"{crate} depends on {name}, which can reach a secret value")
        if name == "leyline-core" and "vault" in features.split(","):
            found.append(f"{crate} turns on leyline-core's `vault` feature")
    return sorted(set(found))


def cargo(*args: str) -> str:
    result = subprocess.run(["cargo", *args], cwd=CORE, check=True, capture_output=True, text=True)
    return result.stdout


def main() -> int:
    metadata = json.loads(cargo("metadata", "--locked", "--format-version", "1", "--no-deps"))
    crates = sorted(p["name"] for p in metadata["packages"] if serves_claude(p["name"]))
    if not crates:
        print("boundaries: no crate that serves Claude exists yet; nothing to check")
        return 0
    problems = []
    for crate in crates:
        tree = cargo("tree", "--locked", "-p", crate, "-e", "normal,build", "--prefix", "none", "-f", "{p}|{f}")
        problems += violations(crate, tree)
        cargo("check", "--locked", "-p", crate)
    for problem in problems:
        print(f"boundaries: {problem}", file=sys.stderr)
    print(f"boundaries: {len(crates)} crate(s) that serve Claude checked, {len(problems)} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
