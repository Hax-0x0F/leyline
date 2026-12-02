# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Test check_boundaries.py with synthetic `cargo tree` and metadata
output, and against the real workspace with a temporary crate that breaks
the rule."""

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
from check_boundaries import declared, violations  # noqa: E402 - bytecode must be off first

SCRIPT = Path(__file__).resolve().parent / "check_boundaries.py"
CORE = Path(__file__).resolve().parent.parent / "core"


class Boundaries(unittest.TestCase):
    def test_every_crate_must_say(self) -> None:
        def package(name: str, metadata: object) -> dict:
            return {"name": name, "metadata": metadata}

        serving, problems = declared(
            [
                package("leyline-cli", {"leyline": {"serves-claude": True}}),
                package("leyline-core", {"leyline": {"serves-claude": False}}),
                package("leyline-mcp", None),
                package("leyline-other", {"leyline": {}}),
                package("leyline-string", {"leyline": {"serves-claude": "yes"}}),
            ]
        )
        self.assertEqual(serving, ["leyline-cli"])
        self.assertEqual(len(problems), 3)
        self.assertTrue(all("does not say" in p for p in problems))

    def test_clean_tree(self) -> None:
        tree = "leyline-gateway v0.1.0 (/x)|\nleyline-core v0.1.0 (/y)|\nserde v1.0.229|derive,std\n"
        self.assertEqual(violations("leyline-gateway", tree), [])

    def test_forbidden_crate_directly_or_not(self) -> None:
        for name in ("leyline-sealed", "leyline-vault", "leyline-vault-protocol", "leyline-helpers"):
            tree = f"leyline-gateway v0.1.0 (/x)|\nsomething v1.0.0|\n{name} v0.1.0 (/z)|\n"
            self.assertEqual(len(violations("leyline-gateway", tree)), 1, name)

    def test_core_with_vault(self) -> None:
        tree = "leyline-hub v0.1.0 (/x)|\nleyline-core v0.1.0 (/y)|default,vault\n"
        self.assertEqual(violations("leyline-hub", tree), ["leyline-hub turns on leyline-core's `vault` feature"])
        # A feature whose name only contains the word is not `vault`.
        tree = "leyline-hub v0.1.0 (/x)|\nleyline-core v0.1.0 (/y)|vaultless\n"
        self.assertEqual(violations("leyline-hub", tree), [])


class RealWorkspace(unittest.TestCase):
    """The script on a copy of the real workspace, with one more crate. Slow:
    it runs cargo."""

    HEAD = '[package]\nname = "leyline-probe"\nversion = "0.1.0"\nedition = "2024"\npublish = false\n'

    def run_with(self, manifest: str) -> subprocess.CompletedProcess[str]:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # The script finds core/ beside its own folder.
            shutil.copytree(CORE, root / "core", ignore=shutil.ignore_patterns("target"))
            # The core includes the schema from outside its folder.
            shutil.copytree(CORE.parent / "schema", root / "schema")
            (root / "scripts").mkdir()
            shutil.copy(SCRIPT, root / "scripts" / "check_boundaries.py")
            probe = root / "core" / "crates" / "leyline-probe"
            (probe / "src").mkdir(parents=True)
            (probe / "Cargo.toml").write_text(manifest)
            (probe / "src" / "lib.rs").write_text("")
            workspace = root / "core" / "Cargo.toml"
            text = workspace.read_text()
            workspace.write_text(text.replace("members = [", 'members = ["crates/leyline-probe", ', 1))
            # Add the probe to the copied Cargo.lock, changing nothing else.
            subprocess.run(
                ["cargo", "metadata", "--format-version", "1"],
                cwd=root / "core",
                check=True,
                capture_output=True,
            )
            env = dict(os.environ, CARGO_TARGET_DIR=str(CORE / "target" / "boundaries-test"))
            return subprocess.run(
                [sys.executable, "-I", str(root / "scripts" / "check_boundaries.py")],
                capture_output=True,
                text=True,
                env=env,
            )

    def test_a_crate_that_does_not_say_fails(self) -> None:
        result = self.run_with(self.HEAD)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("leyline-probe does not say", result.stderr)

    def test_a_crate_that_serves_claude_and_turns_on_vault_fails(self) -> None:
        manifest = (
            self.HEAD
            + "\n[package.metadata.leyline]\nserves-claude = true\n\n[dependencies]\n"
            + 'leyline-core = { path = "../leyline-core" }\n'
        )
        result = self.run_with(manifest)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("leyline-probe turns on leyline-core's `vault` feature", result.stderr)

    def test_a_crate_that_serves_claude_and_reaches_a_value_crate_fails(self) -> None:
        manifest = (
            self.HEAD
            + "\n[package.metadata.leyline]\nserves-claude = true\n\n[dependencies]\n"
            + 'leyline-sealed = { path = "../leyline-sealed" }\n'
        )
        result = self.run_with(manifest)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("leyline-probe depends on leyline-sealed", result.stderr)

    def test_without_vault_it_passes_and_the_cli_is_checked(self) -> None:
        manifest = (
            self.HEAD
            + "\n[package.metadata.leyline]\nserves-claude = true\n\n[dependencies]\n"
            + 'leyline-core = { path = "../leyline-core", default-features = false }\n'
        )
        result = self.run_with(manifest)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("(leyline-cli, leyline-probe)", result.stdout)


if __name__ == "__main__":
    unittest.main()
