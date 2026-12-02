# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Check that no crate that serves Claude can reach a secret value (ADR 0004).

Secret values live in `leyline-sealed`, and are read by `leyline-vault`, the
vault helper and its channel (`leyline-vault-protocol`, `leyline-helpers`,
`leyline-vault-helper`), and by `leyline-core` with its `vault` feature.
A crate that serves Claude must depend on none of them, directly or not,
and must not turn on `leyline-core/vault`.

**Every workspace crate says whether it serves Claude**, in its manifest:

    [package.metadata.leyline]
    serves-claude = true   # or false

A crate without it, or with another value, fails the check, so a new crate
cannot be missed by its name. The `leyline` CLI serves Claude, because
Claude can run it through Bash (decided on 2026-12-02). **The check fails if
no crate serves Claude**, so it can never pass by checking nothing.

Each crate that serves Claude is checked on its own, with
`cargo tree -p <crate>`, so features that other workspace members turn on
cannot hide a use, and is built alone with `cargo check -p <crate>`. A
build of the whole workspace unifies features, so a release of such a
crate is built with `-p <crate>` alone.
"""

import json
import subprocess
import sys
from pathlib import Path

CORE = Path(__file__).resolve().parent.parent / "core"
FORBIDDEN = {
    "leyline-sealed",
    "leyline-vault",
    "leyline-vault-protocol",
    "leyline-helpers",
    "leyline-vault-helper",
}


def declared(packages: list[dict]) -> tuple[list[str], list[str]]:
    """The crates that serve Claude, and problems: a crate that does not say
    whether it does, or says it with anything but `true` or `false`."""
    serving, problems = [], []
    for package in packages:
        name = package["name"]
        value = ((package.get("metadata") or {}).get("leyline") or {}).get("serves-claude")
        if value is True:
            serving.append(name)
        elif value is not False:
            problems.append(
                f"{name} does not say whether it serves Claude: add `[package.metadata.leyline]` "
                "with `serves-claude = true` or `false` to its Cargo.toml"
            )
    return sorted(serving), sorted(problems)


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


class CargoFailed(Exception):
    """A cargo command failed; the check cannot pass."""


def cargo(*args: str) -> str:
    result = subprocess.run(["cargo", *args], cwd=CORE, capture_output=True, text=True)
    if result.returncode != 0:
        raise CargoFailed(f"`cargo {' '.join(args)}` failed:\n{result.stderr.strip()}")
    return result.stdout


def main() -> int:
    metadata = json.loads(cargo("metadata", "--locked", "--format-version", "1", "--no-deps"))
    members = set(metadata["workspace_members"])
    packages = [p for p in metadata["packages"] if p["id"] in members]
    crates, problems = declared(packages)
    if not crates and not problems:
        problems.append("no crate says that it serves Claude, so nothing would be checked")
    for crate in crates:
        tree = cargo("tree", "--locked", "-p", crate, "-e", "normal,build", "--prefix", "none", "-f", "{p}|{f}")
        if not tree.strip():
            problems.append(f"cargo tree gave nothing for {crate}")
        problems += violations(crate, tree)
        cargo("check", "--locked", "-p", crate)
    for problem in problems:
        print(f"boundaries: {problem}", file=sys.stderr)
    print(
        f"boundaries: {len(packages)} crate(s), {len(crates)} that serve Claude checked "
        f"({', '.join(crates) or 'none'}), {len(problems)} problem(s)"
    )
    return 1 if problems else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except CargoFailed as error:
        print(f"boundaries: {error}", file=sys.stderr)
        sys.exit(1)
