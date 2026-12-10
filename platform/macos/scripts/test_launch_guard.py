# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Test the GUI loops' launch guard of ADR 0027 (docs/adr/0027-approvals-in-herdr-gui-loops.md).

Two parts, neither needs a GUI session or the Debug app:

- every GUI loop (scripts/ui-*.sh) starts the Debug app only through `ui.sh launch`, and `ui.sh`
  starts it only after scripts/launch-guard.sh has passed, with --ui-test;
- the guard refuses what the ADR rules out: no --logins-state, a path outside .build/ui and
  $TMPDIR/leyline-ui-*, ~/.ssh, a vault file, an unknown argument.

The guard runs with HOME and TMPDIR pointed at a temporary folder, so it never looks at the real
home folder. scripts/check-macos.sh runs this file.
"""

import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
SCRIPTS = Path(__file__).resolve().parent
MACOS = SCRIPTS.parent
REPO = MACOS.parent.parent
GUARD = SCRIPTS / "launch-guard.sh"
FIXTURE = REPO / "core/crates/leyline-vault/tests/fixtures/kdbx/v4-argon2id.kdbx"

# Ways to start an app other than `ui.sh launch`: open(1), the bundle's binary, AppleScript,
# Launch Services and launchd.
DIRECT_LAUNCH = [
    (re.compile(r"(^|[;&|(){`]|\b(?:then|do|else|exec|xargs|command|env|nohup))\s*(/usr/bin/)?open(\s|$)"), "open(1)"),
    (re.compile(r"Contents/MacOS"), "the bundle's binary"),
    (re.compile(r"\.app/Contents"), "a path inside the bundle"),
    (re.compile(r"\bosascript\b"), "AppleScript"),
    (re.compile(r"\blsregister\b|\blaunchctl\b"), "Launch Services or launchd"),
    (re.compile(r"(^|[;&|(]|\bexec)\s*\"\$app\""), "the app's path as a command"),
    (re.compile(r"\s--args(\s|$)"), "open(1)'s --args"),
]


def code_lines(text):
    """The lines of a shell script without whole-line comments, with their numbers."""
    for number, line in enumerate(text.splitlines(), 1):
        if not line.lstrip().startswith("#"):
            yield number, line


def direct_launches(text):
    """Each (line number, what) where a GUI loop starts the app itself."""
    found = []
    for number, line in code_lines(text):
        for pattern, what in DIRECT_LAUNCH:
            if pattern.search(line):
                found.append((number, what))
    return found


def loop_problems(text):
    """Why a GUI loop script does not launch the app only through the guard, or an empty list."""
    problems = [f"line {n}: starts the app with {what}, not through ui.sh launch" for n, what in direct_launches(text)]
    if not re.search(r'^ui="\$here/scripts/ui\.sh"$', text, re.M):
        problems.append('no ui="$here/scripts/ui.sh"')
    if not re.search(r'"\$ui" launch\b', text):
        problems.append('never calls "$ui" launch')
    return problems


def ui_problems(text):
    """Why ui.sh may start the app without the guard, or an empty list."""
    problems = []
    opens = [(n, line) for n, line in code_lines(text) if DIRECT_LAUNCH[0][0].search(line)]
    if len(opens) != 1:
        return [f"ui.sh starts the app {len(opens)} times; only `launch` may, once"]
    open_line, line = opens[0]
    if "--ui-test" not in line:
        problems.append(f"line {open_line}: the launch does not pass --ui-test")
    lines = text.splitlines()
    block_start = next((i for i in range(open_line - 1, -1, -1) if lines[i].startswith("launch)")), None)
    if block_start is None:
        return [*problems, f"line {open_line}: the app is started outside the launch command"]
    # The guard is the first command of `launch)`, unconditional: under `set -eu` its refusal ends ui.sh.
    block = [line for line in lines[block_start + 1 : open_line - 1] if not line.lstrip().startswith("#")]
    if not block or not re.fullmatch(r'  "\$here/scripts/launch-guard\.sh" launch "\$@"', block[0]):
        problems.append('the launch command does not first run launch-guard.sh launch "$@"')
    if not re.search(r"^set -eu$", text, re.M):
        problems.append("ui.sh does not stop at the guard's refusal: no set -eu")
    return problems


class LoopsUseTheGuard(unittest.TestCase):
    def test_every_gui_loop_launches_only_through_ui_sh(self):
        loops = sorted(SCRIPTS.glob("ui-*.sh"))
        self.assertGreaterEqual(len(loops), 7)
        for path in loops:
            with self.subTest(loop=path.name):
                self.assertEqual(loop_problems(path.read_text()), [])

    def test_ui_sh_starts_the_app_only_after_the_guard(self):
        self.assertEqual(ui_problems((SCRIPTS / "ui.sh").read_text()), [])

    def test_ui_sh_checks_a_vault_file_before_the_app_gets_it(self):
        text = (SCRIPTS / "ui.sh").read_text()
        block = re.search(r"^settings-map-kdbx\)\n(.*?)\n  ;;", text, re.M | re.S)
        self.assertIsNotNone(block)
        guard_at = block.group(1).find('launch-guard.sh" vault-file')
        self.assertGreaterEqual(guard_at, 0)
        self.assertLess(guard_at, block.group(1).find("request action=settings-map-kdbx"))

    def test_a_loop_that_starts_the_app_itself_is_found(self):
        good = 'ui="$here/scripts/ui.sh"\n"$ui" launch --open "$ws"\n'
        self.assertEqual(loop_problems(good), [])
        for bad in [
            'open -n "$here/.build/Leyline Debug.app" --args --open "$ws"',
            '[ -d "$app" ] && open "$app"',
            '"$here/.build/Leyline Debug.app/Contents/MacOS/Leyline" --open "$ws" &',
            "osascript -e 'tell application \"Leyline Debug\" to activate'",
            '/usr/bin/open -a "Leyline Debug"',
        ]:
            with self.subTest(line=bad):
                self.assertNotEqual(loop_problems(good + bad + "\n"), [])
        self.assertNotEqual(loop_problems('"$ui" quit\n'), [])
        # Words such as "open" in arguments and comments are not a launch.
        self.assertEqual(loop_problems(good + '"$ui" open document "$note"\n# open the app\n'), [])

    def test_a_ui_sh_without_the_guard_is_found(self):
        text = (SCRIPTS / "ui.sh").read_text()
        without = text.replace('  "$here/scripts/launch-guard.sh" launch "$@"\n', "")
        self.assertNotEqual(ui_problems(without), [])
        self.assertNotEqual(ui_problems(text.replace(" --ui-test ", " ")), [])
        self.assertNotEqual(ui_problems(text + 'other) open "$app" ;;\n'), [])


class GuardRefuses(unittest.TestCase):
    def setUp(self):
        base = tempfile.TemporaryDirectory(prefix="leyline-guard-test-")
        self.addCleanup(base.cleanup)
        self.base = Path(base.name).resolve()
        self.tmp = self.base / "tmp"
        self.home = self.tmp / "leyline-ui-home"
        self.ok = self.tmp / "leyline-ui-test"
        self.outside = self.base / "elsewhere"
        for d in (self.home / ".ssh", self.ok / "ws", self.outside / "ws"):
            d.mkdir(parents=True)
        self.state = str(self.ok / "no-logins-state.json")
        self.ws = str(self.ok / "ws")

    def guard(self, *args):
        env = {"PATH": "/usr/bin:/bin", "HOME": str(self.home), "TMPDIR": str(self.tmp)}
        return subprocess.run(["/bin/sh", str(GUARD), *args], env=env, capture_output=True, text=True, check=False)

    def assert_allowed(self, *args):
        done = self.guard(*args)
        self.assertEqual(done.returncode, 0, done.stderr)

    def assert_refused(self, *args, says=""):
        done = self.guard(*args)
        self.assertEqual(done.returncode, 2, f"allowed: {args}")
        self.assertIn("ui guard (ADR 0027)", done.stderr)
        self.assertIn(says, done.stderr)

    def launch(self, *extra, state=True, open_ws=True):
        args = ["launch", "-AppleLanguages", "(en)"]
        if state:
            args += ["--logins-state", self.state]
        if open_ws:
            args += ["--open", self.ws]
        return [*args, *extra]

    def test_a_launch_on_synthetic_data_starts(self):
        self.assert_allowed(*self.launch("--document", "spaces/lab/notes/backups.md", "--select", "x"))
        ui = str(MACOS / ".build/ui/guard-test-does-not-exist/workspace")
        self.assert_allowed("launch", "--logins-state", self.state, "--open", ui)
        self.assert_allowed(
            *self.launch(
                "-NSSplitView Subview Frames LeylineMainSplit",
                "(...)",
                "--ssh-agent-socket",
                str(self.ok / "agent.sock"),
                "--ssh-state-dir",
                str(self.ok / "state"),
                "--rdp-state-dir",
                str(self.ok / "rdp-state"),
                "--rdp-helper",
                str(self.ok / "rdp-helper"),
                "--no-external-apps",
                "--web-store-salt",
                "s",
                "--ui-test",
            )
        )
        self.assert_allowed("launch", "--logins-state", self.state, "--open-example")

    def test_without_local_state_in_memory(self):
        self.assert_refused(*self.launch(state=False), says="--logins-state")
        self.assert_refused(*self.launch(state=False), "--logins-state", says="needs a value")

    def test_without_a_workspace_to_open(self):
        self.assert_refused(*self.launch(open_ws=False), says="--open")

    def test_every_path_flag_outside_the_roots(self):
        flags = [
            "--open",
            "--file-store",
            "--drafts",
            "--logins-state",
            "--file-copy-to",
            "--example-folder",
            "--ssh-state-dir",
            "--web-state-dir",
            "--git-state-dir",
            "--rdp-state-dir",
            "--rdp-helper",
            "--git-program",
            "--git-ssh-program",
            "--ssh-agent-socket",
        ]
        for flag in flags:
            with self.subTest(flag=flag):
                self.assert_refused(*self.launch(flag, str(self.outside / "ws")), says="neither under")
                self.assert_refused(*self.launch(flag, "ws"), says="absolute path")

    def test_paths_that_only_look_inside(self):
        refused = [
            str(self.ok / ".." / ".." / "elsewhere" / "ws"),
            str(self.tmp / "leyline-ui-"),
            str(self.tmp / "leyline-other"),
            str(self.tmp),
            str(MACOS / ".build" / "uix"),
            str(MACOS / ".build"),
        ]
        for path in refused:
            with self.subTest(path=path):
                self.assert_refused(*self.launch("--file-store", path))

    def test_a_link_out_of_the_roots(self):
        (self.ok / "link").symlink_to(self.outside / "ws")
        (self.ok / "file-link").symlink_to(self.outside / "state.json")
        self.assert_refused(*self.launch("--file-store", str(self.ok / "link" / "store")), says="elsewhere")
        self.assert_refused(*self.launch("--logins-state", str(self.ok / "file-link")), says="elsewhere")
        (self.ok / "loop").symlink_to(self.ok / "loop")
        self.assert_refused(*self.launch("--drafts", str(self.ok / "loop")), says="cannot resolve")

    def test_ssh_folders(self):
        # The fake home folder is under the roots: only the ~/.ssh rule refuses it.
        self.assert_refused(*self.launch("--ssh-state-dir", str(self.home / ".ssh")), says="~/.ssh")
        self.assert_refused(*self.launch("--git-program", str(self.home / ".ssh" / "x")), says="~/.ssh")
        self.assert_refused(*self.launch("--ssh-state-dir", str(self.ok / ".ssh" / "keys")), says=".ssh folder")

    def test_vault_files(self):
        self.assert_refused(*self.launch("--file-store", str(self.ok / "lab.kdbx")), says="vault file")
        self.assert_refused(*self.launch("--file-store", str(self.ok / "Lab.KDBX")), says="vault file")
        self.assert_refused(*self.launch("--file-store", str(FIXTURE)), says="vault file")
        self.assertTrue(FIXTURE.is_file())
        self.assert_allowed("vault-file", str(FIXTURE))
        self.assert_allowed("vault-file", "lab.kdbx")
        self.assert_refused("vault-file", str(self.ok / "lab.kdbx"), says="vault file")
        self.assert_refused("vault-file", str(self.outside / "lab.kdbx"), says="vault file")
        self.assert_refused("vault-file", str(FIXTURE), str(self.outside / "lab.keyx"), says="neither under")
        self.assert_refused("vault-file", str(self.home / ".ssh" / "id"), says="~/.ssh")

    def test_unknown_arguments(self):
        for extra in [
            ["--bw-program", str(self.ok / "bw")],
            ["-LeylineBwProgram", "/usr/local/bin/bw"],
            [str(self.ok / "ws")],
            ["--document", "/etc/hosts"],
            ["--document", "../../x.md"],
            ["--document", "a/../../x.md"],
        ]:
            with self.subTest(extra=extra):
                self.assert_refused(*self.launch(*extra))


if __name__ == "__main__":
    unittest.main()
