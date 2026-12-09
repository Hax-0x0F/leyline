# /// script
# requires-python = ">=3.12"
# dependencies = ["pyyaml==6.0.3"]
# ///
"""Test check_skills.py, and that the SKILL.md written by fetch_apple_hig.py passes it."""

import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
from check_skills import file_problems, skill_problems  # noqa: E402 - bytecode must be off first
from fetch_apple_hig import NAME, skill_text  # noqa: E402

GOOD = "---\nname: leyline-demo\ndescription: Use for demo work.\n---\n\n# Demo\n\nDo the work.\n"


class SkillTextTest(unittest.TestCase):
    def test_good_skill_passes(self):
        self.assertEqual(skill_problems("leyline-demo", GOOD), [])

    def test_downloaded_copy_skill_text_passes(self):
        self.assertEqual(skill_problems(NAME, skill_text()), [])

    def test_bad_skills_are_found(self):
        cases = {
            "no frontmatter": "# Demo\n",
            "unclosed": "---\nname: leyline-demo\n",
            "invalid yaml": "---\nname: [leyline-demo\ndescription: x\n---\nBody\n",
            "not a mapping": "---\n- leyline-demo\n---\nBody\n",
            "name mismatch": GOOD.replace("name: leyline-demo", "name: leyline-other"),
            "missing description": "---\nname: leyline-demo\n---\nBody\n",
            "empty description": GOOD.replace("Use for demo work.", '""'),
            "angle brackets": GOOD.replace("Use for demo work.", "Use for <demo> work."),
            "too long": GOOD.replace("Use for demo work.", "x" * 1025),
            "allowed-tools": GOOD.replace("---\n\n", "allowed-tools: Bash(*)\n---\n\n"),
            "hooks": GOOD.replace("---\n\n", "hooks: {}\n---\n\n"),
            "no body": "---\nname: leyline-demo\ndescription: Use for demo work.\n---\n\n",
            "inline command": GOOD + "\nStatus: !`git status`\n",
            "block command": GOOD + "\n```!\ngit status\n```\n",
        }
        for label, text in cases.items():
            with self.subTest(label):
                self.assertNotEqual(skill_problems("leyline-demo", text), [])


class LayoutTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)

    def tearDown(self):
        self.temporary.cleanup()

    def write(self, name: str, text: str = GOOD) -> str:
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return name

    def test_valid_layout_passes(self):
        names = [self.write(".claude/skills/leyline-demo/SKILL.md"), self.write(".claude/skills/leyline-demo/more.md")]
        self.assertEqual(file_problems(names, self.root), [])

    def test_layout_problems_are_found(self):
        cases = {
            "tracked download": [self.write(".claude/skills/leyline-apple-hig/SKILL.md")],
            "wrong folder name": [self.write(".claude/skills/demo/SKILL.md", GOOD.replace("leyline-demo", "demo"))],
            "file outside a folder": [self.write(".claude/skills/SKILL.md")],
            "script in a skill": [
                self.write(".claude/skills/leyline-demo/SKILL.md"),
                self.write(".claude/skills/leyline-demo/run.sh", "echo\n"),
            ],
            "plugin manifest": [
                self.write(".claude/skills/leyline-demo/SKILL.md"),
                self.write(".claude/skills/leyline-demo/.claude-plugin/plugin.json", "{}\n"),
            ],
            "no SKILL.md": [self.write(".claude/skills/leyline-empty/notes.md")],
        }
        for label, names in cases.items():
            with self.subTest(label):
                self.assertNotEqual(file_problems(names, self.root), [])

    def test_baseline_managed_skills_are_left_alone(self):
        managed = '{"managed": {".claude/skills/humanizer/SKILL.md": "x", ".claude/skills/repo-herdr/SKILL.md": "x"}}'
        self.write(".baseline.json", managed)
        names = [
            self.write(".claude/skills/humanizer/SKILL.md"),
            self.write(".claude/skills/humanizer/LICENSE"),
            self.write(".claude/skills/repo-herdr/SKILL.md"),
        ]
        self.assertEqual(file_problems(names, self.root), [])

    def test_an_unmanaged_skill_without_the_prefix_is_found(self):
        self.write(".baseline.json", '{"managed": {".claude/skills/humanizer/SKILL.md": "x"}}')
        names = [self.write(".claude/skills/repo-herdr/SKILL.md", GOOD.replace("leyline-demo", "repo-herdr"))]
        self.assertNotEqual(file_problems(names, self.root), [])

    def test_a_baseline_named_skill_keeps_its_name_and_is_checked(self):
        good = [self.write(".claude/skills/verify/SKILL.md", GOOD.replace("leyline-demo", "verify"))]
        self.assertEqual(file_problems(good, self.root), [])
        bad = [self.write(".claude/skills/verify/SKILL.md", GOOD)]
        self.assertNotEqual(file_problems(bad, self.root), [])

    def test_a_link_is_found(self):
        self.write("elsewhere.md")
        link = self.root / ".claude/skills/leyline-demo/extra.md"
        self.write(".claude/skills/leyline-demo/SKILL.md")
        link.symlink_to(self.root / "elsewhere.md")
        names = [".claude/skills/leyline-demo/SKILL.md", ".claude/skills/leyline-demo/extra.md"]
        self.assertEqual(len(file_problems(names, self.root)), 1)


if __name__ == "__main__":
    unittest.main()
