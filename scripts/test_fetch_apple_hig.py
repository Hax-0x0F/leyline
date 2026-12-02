# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Test fetch_apple_hig.py against local fixture repositories. It never uses the network."""

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
import fetch_apple_hig as fetcher  # noqa: E402 - bytecode must be off first
from fetch_apple_hig import RELATIVE_TARGET, Refused  # noqa: E402

FIXTURE = {
    "LICENSE": "MIT fixture\n",
    "NOTICE": "Fixture notice\n",
    "routing-index.md": "# Index\n",
    "references/hig/designing-for-macos.md": "# macOS\n",
    "references/hig/buttons.md": "# Buttons\n",
    # These must never reach the target.
    "SKILL.md": "---\nname: apple-hig\n---\n!`touch ran-from-skill`\n",
    "README.md": "# Upstream\n",
    "commands/duo.md": "Copy me into your home directory.\n",
    "scripts/hig_route.py": "open('ran-from-script', 'w')\n",
}
KEPT = {"LICENSE", "NOTICE", "routing-index.md", "references/hig/designing-for-macos.md", "references/hig/buttons.md"}


def sh(*args: str, cwd: Path) -> str:
    env = fetcher.git_env(cwd, "file")
    env.update(GIT_AUTHOR_DATE="2026-01-01T00:00:00Z", GIT_COMMITTER_DATE="2026-01-01T00:00:00Z")
    command = ["git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.com", *args]
    return subprocess.run(command, cwd=cwd, env=env, check=True, capture_output=True, text=True).stdout.strip()


def make_upstream(where: Path, extra: dict[str, str] | None = None, link: str | None = None) -> tuple[str, str]:
    where.mkdir()
    sh("init", "--quiet", "--initial-branch=main", cwd=where)
    for name, text in {**FIXTURE, **(extra or {})}.items():
        path = where / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
    if link:
        (where / link).symlink_to("/etc/hosts")
    sh("add", "--all", cwd=where)
    sh("commit", "--quiet", "--message", "fixture", cwd=where)
    return where.as_uri(), sh("rev-parse", "HEAD", cwd=where)


def make_checkout(where: Path, ignored: bool = True) -> Path:
    (where / ".claude" / "skills").mkdir(parents=True)
    sh("init", "--quiet", cwd=where)
    if ignored:
        (where / ".gitignore").write_text(f"/{RELATIVE_TARGET.as_posix()}/\n", encoding="utf-8")
    return where


def answer(reply: bool):
    asked = []

    def ask(plan: str) -> bool:
        asked.append(plan)
        return reply

    return ask, asked


class FetchTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.base = Path(self.temporary.name)
        self.source, self.commit = make_upstream(self.base / "upstream")
        self.files = {name: text.encode() for name, text in FIXTURE.items() if name in KEPT}
        self.expected = fetcher.digest(self.files)

    def tearDown(self):
        self.temporary.cleanup()

    def workdir(self) -> Path:
        return Path(tempfile.mkdtemp(dir=self.base))

    def run_fetch(self, root: Path, reply: bool = True, **changes):
        options = {"source": self.source, "commit": self.commit, "expected": self.expected, "protocols": "file"}
        options.update(changes)
        ask, asked = answer(reply)
        return fetcher.run(root, ask, **options), asked

    def test_keeps_only_references_and_writes_its_own_skill(self):
        root = make_checkout(self.base / "checkout")
        target, asked = self.run_fetch(root)
        self.assertEqual(target, root / RELATIVE_TARGET)
        self.assertIn(self.commit, asked[0])
        found = {p.relative_to(target).as_posix() for p in target.rglob("*") if p.is_file()}
        self.assertEqual(found, KEPT | {"SKILL.md"})
        self.assertEqual((target / "SKILL.md").read_text(encoding="utf-8"), fetcher.skill_text(self.commit))
        for name in KEPT:
            self.assertEqual((target / name).read_bytes(), self.files[name])
        self.assertEqual(list(root.rglob("ran-from-*")), [])

    def test_only_the_pinned_files_are_read(self):
        files = fetcher.fetch(self.source, self.commit, self.workdir(), "file")
        self.assertEqual(set(files), KEPT)

    def test_refuses_without_confirmation(self):
        root = make_checkout(self.base / "checkout")
        with self.assertRaises(Refused):
            self.run_fetch(root, reply=False)
        self.assertFalse(os.path.lexists(root / RELATIVE_TARGET))

    def test_refuses_an_existing_copy_and_leaves_it_alone(self):
        root = make_checkout(self.base / "checkout")
        existing = root / RELATIVE_TARGET
        existing.mkdir()
        (existing / "SKILL.md").write_text("someone else's\n", encoding="utf-8")
        with self.assertRaises(Refused):
            self.run_fetch(root)
        self.assertEqual((existing / "SKILL.md").read_text(encoding="utf-8"), "someone else's\n")

    def test_refuses_a_target_that_is_a_link(self):
        root = make_checkout(self.base / "checkout")
        elsewhere = self.base / "home-skills"
        elsewhere.mkdir()
        (root / RELATIVE_TARGET).symlink_to(elsewhere, target_is_directory=True)
        with self.assertRaises(Refused):
            self.run_fetch(root)
        self.assertEqual(list(elsewhere.iterdir()), [])

    def test_refuses_a_skills_folder_that_is_a_link(self):
        root = self.base / "checkout"
        (root / ".claude").mkdir(parents=True)
        elsewhere = self.base / "home-skills"
        elsewhere.mkdir()
        (root / ".claude" / "skills").symlink_to(elsewhere, target_is_directory=True)
        sh("init", "--quiet", cwd=root)
        with self.assertRaises(Refused):
            self.run_fetch(root)
        self.assertEqual(list(elsewhere.iterdir()), [])

    def test_refuses_when_git_does_not_ignore_the_target(self):
        root = make_checkout(self.base / "checkout", ignored=False)
        with self.assertRaises(Refused):
            self.run_fetch(root)
        self.assertFalse(os.path.lexists(root / RELATIVE_TARGET))

    def test_refuses_a_digest_mismatch_and_writes_nothing(self):
        root = make_checkout(self.base / "checkout")
        with self.assertRaises(Refused):
            self.run_fetch(root, expected="0" * 64)
        self.assertFalse(os.path.lexists(root / RELATIVE_TARGET))

    def test_refuses_another_commit(self):
        root = make_checkout(self.base / "checkout")
        with self.assertRaises(Refused):
            self.run_fetch(root, commit="1" * 40)
        with self.assertRaises(Refused):
            self.run_fetch(root, commit=self.commit[:7])
        self.assertFalse(os.path.lexists(root / RELATIVE_TARGET))

    def test_refuses_a_link_anywhere_in_the_download(self):
        for link in ("references/hig/linked.md", "docs-link"):
            source, commit = make_upstream(self.base / f"upstream-{link.replace('/', '-')}", link=link)
            with self.subTest(link), self.assertRaises(Refused):
                fetcher.fetch(source, commit, self.workdir(), "file")

    def test_refuses_a_download_without_its_licence(self):
        upstream = self.base / "no-licence"
        source, _ = make_upstream(upstream)
        sh("rm", "--quiet", "LICENSE", cwd=upstream)
        sh("commit", "--quiet", "--message", "drop licence", cwd=upstream)
        with self.assertRaises(Refused):
            fetcher.fetch(source, sh("rev-parse", "HEAD", cwd=upstream), self.workdir(), "file")

    def test_refuses_a_protocol_that_is_not_allowed(self):
        with self.assertRaises(Refused):
            fetcher.fetch(self.source, self.commit, self.workdir(), "https")

    def test_refuses_without_a_terminal_or_in_ci(self):
        with mock.patch.dict(os.environ, {"CI": "true"}), self.assertRaises(Refused):
            fetcher.ask_in_terminal("plan")
        with (
            mock.patch.dict(os.environ, {"CI": ""}),
            mock.patch.object(sys.stdin, "isatty", return_value=False),
            self.assertRaises(Refused),
        ):
            fetcher.ask_in_terminal("plan")


class SelectTest(unittest.TestCase):
    BASE = [("100644", "blob", "a" * 40, name) for name in ("LICENSE", "NOTICE", "routing-index.md")] + [
        ("100644", "blob", "b" * 40, "references/hig/designing-for-macos.md")
    ]

    def test_unsafe_entries_are_refused(self):
        for entry in (
            ("100644", "blob", "c" * 40, "../outside.md"),
            ("100644", "blob", "c" * 40, "/etc/outside.md"),
            ("100644", "blob", "c" * 40, "references/hig/../../x.md"),
            ("100644", "blob", "c" * 40, "references\\hig\\x.md"),
            ("120000", "blob", "c" * 40, "references/hig/x.md"),
            ("160000", "commit", "c" * 40, "vendor"),
            ("100755", "blob", "c" * 40, "references/hig/x.md"),
        ):
            with self.subTest(entry[3]), self.assertRaises(Refused):
                fetcher.select([*self.BASE, entry])

    def test_other_files_are_skipped(self):
        extra = [("100755", "blob", "c" * 40, "scripts/hig_route.py"), ("100644", "blob", "c" * 40, "SKILL.md")]
        self.assertEqual(len(fetcher.select(self.BASE + extra)), 4)

    def test_pinned_values_have_the_right_form(self):
        self.assertRegex(fetcher.COMMIT, r"^[0-9a-f]{40}$")
        self.assertRegex(fetcher.CONTENT_SHA256, r"^[0-9a-f]{64}$")
        self.assertTrue(fetcher.REPOSITORY.startswith("https://"))


if __name__ == "__main__":
    unittest.main()
