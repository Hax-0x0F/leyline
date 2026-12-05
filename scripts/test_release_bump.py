# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Test scripts/release-bump.sh on a copy of the files it edits.

The copy lives in a temporary folder and CARGO_HOME points to an empty one, so the test
also shows the bump needs no Cargo registry cache. The real files are never written.
"""

import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parent.parent
FILES = ["scripts/release-bump.sh", "core/Cargo.toml", "core/Cargo.lock", "platform/macos/run.sh"]
NEW = "9.8.7"


def packages(lock):
    """Map each [[package]] block of a lock file to (name, version, has_source)."""
    out = []
    for block in lock.split("[[package]]")[1:]:
        name = re.search(r'^name = "(.*)"$', block, re.M).group(1)
        version = re.search(r'^version = "(.*)"$', block, re.M).group(1)
        out.append((name, version, bool(re.search(r"^source = ", block, re.M))))
    return out


class ReleaseBumpTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name) / "repo"
        for rel in FILES:
            (self.work / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / rel, self.work / rel)
        self.cargo_home = Path(tmp.name) / "empty-cargo-home"
        self.cargo_home.mkdir()
        self.real = {rel: (ROOT / rel).read_bytes() for rel in FILES}

    def bump(self, version):
        env = {**os.environ, "CARGO_HOME": str(self.cargo_home)}
        return subprocess.run(
            ["sh", str(self.work / "scripts/release-bump.sh"), version],
            capture_output=True, text=True, env=env, check=False,
        )  # fmt: skip

    def test_bump_needs_no_registry_cache_and_changes_only_versions(self):
        before = (self.work / "core/Cargo.lock").read_text()
        result = self.bump(NEW)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(list(self.cargo_home.iterdir()), [], "the bump used CARGO_HOME")

        toml = (self.work / "core/Cargo.toml").read_text()
        section = toml.split("[workspace.package]")[1].split("\n[")[0]
        self.assertIn(f'version = "{NEW}"', section)
        self.assertIn(f"<string>{NEW}</string>", (self.work / "platform/macos/run.sh").read_text())

        after = (self.work / "core/Cargo.lock").read_text()
        old_pkgs, new_pkgs = packages(before), packages(after)
        self.assertEqual(len(old_pkgs), len(new_pkgs))
        local = 0
        for (n0, v0, src0), (n1, v1, src1) in zip(old_pkgs, new_pkgs, strict=True):
            self.assertEqual((n0, src0), (n1, src1))
            if src1:
                self.assertEqual(v0, v1, f"{n1} from a registry changed")
            else:
                local += 1
                self.assertEqual(v1, NEW, n1)
        self.assertGreater(local, 0)
        # Nothing but version lines differs.
        a, b = before.splitlines(), after.splitlines()
        self.assertEqual(len(a), len(b))
        for x, y in zip(a, b, strict=True):
            if x != y:
                self.assertTrue(x.startswith("version = ") and y.startswith("version = "), (x, y))
        self.assertFalse((self.work / "core/Cargo.lock.new").exists())

    def test_bad_version_changes_nothing(self):
        result = self.bump("x.y")
        self.assertEqual(result.returncode, 2)
        for rel in FILES:
            self.assertEqual((self.work / rel).read_bytes(), self.real[rel])

    def test_lock_without_workspace_crates_is_refused(self):
        lock = self.work / "core/Cargo.lock"
        lock.write_text('version = 4\n\n[[package]]\nname = "x"\nversion = "1.0.0"\nsource = "r"\n')
        result = self.bump(NEW)
        self.assertEqual(result.returncode, 1)
        self.assertFalse((self.work / "core/Cargo.lock.new").exists())

    def tearDown(self):
        # The real files are never changed by the test.
        for rel in FILES:
            self.assertEqual((ROOT / rel).read_bytes(), self.real[rel], rel)


if __name__ == "__main__":
    unittest.main()
