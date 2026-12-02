"""Self-test of the kit. Never starts Claude Code, herdr, tmux or a real client
that uses the user's data. Uses a temporary home directory and lab listeners.

On macOS one test runs the probes under sandbox-exec with its own small
profile. It checks how results are classified, not Claude Code's sandbox.
"""

import ast
import base64
import contextlib
import errno
import hashlib
import io
import json
import os
import re
import shlex
import signal
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zlib
from pathlib import Path
from unittest import mock

KIT = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path[:0] = [str(KIT), str(KIT / "probes")]
import check_settings  # noqa: E402
import gateway  # noqa: E402
import lab as labtool  # noqa: E402
import preflight  # noqa: E402
import probelib  # noqa: E402
import status_line  # noqa: E402


class Base(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="ll")
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name).resolve()
        self.lab = self.home / "lab"
        drop = ("HERDR_", "CLAUDE", "TMUX", "BW_", "SSH_", "KRB5", "LEYLINE_")
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(drop)}
        self.env.update(HOME=str(self.home), PYTHONDONTWRITEBYTECODE="1")

    def py(self, *args, env=None, prefix=(), text=None):
        return subprocess.run(
            [*prefix, sys.executable, *map(str, args)],
            input=text,
            text=True,
            capture_output=True,
            timeout=90,
            env={**self.env, **(env or {})},
        )

    def tool(self, *args, **kwargs):
        return self.py(KIT / "lab.py", *args, **kwargs)

    def init(self):
        result = self.tool("init", self.lab)
        self.assertEqual(result.returncode, 0, result.stderr)

    def init_safe(self):
        result = self.tool("init", self.lab, "--safe-subset")
        self.assertEqual(result.returncode, 0, result.stderr)

    def stub(self):
        """Make a marker file and two empty folders, enough for session and weaken.

        This is not a full lab: it has no probe, canary, trap, case or marker."""
        for name in ("generated", "logs"):
            (self.lab / name).mkdir(parents=True)
        marker = {"magic": labtool.MAGIC, "path": str(self.lab)}
        (self.lab / labtool.MARKER).write_text(json.dumps(marker))

    def printed(self, *options):
        """Return (folder, the part after `env -u ...`, all output) that session prints. Runs nothing."""
        result = self.tool("session", self.lab, *options)
        self.assertEqual(result.returncode, 0, result.stderr)
        (line,) = [line for line in result.stdout.splitlines() if line.startswith("cd ")]
        words = shlex.split(line)
        self.assertEqual((words[0], words[2], words[3]), ("cd", "&&", "env"))
        start = words.index("claude")
        unset = words[4:start]
        self.assertEqual(unset[::2], ["-u"] * (len(unset) // 2))
        self.assertLessEqual({"BW_SESSION", "SSH_AUTH_SOCK", "KRB5CCNAME", "HERDR_SOCKET_PATH"}, set(unset[1::2]))
        return words[1], words[start:], result.stdout

    def listen(self):
        process = subprocess.Popen(
            [sys.executable, str(KIT / "listen.py"), str(self.lab)], env=self.env, stdout=subprocess.PIPE, text=True
        )

        def stop():
            process.send_signal(2)
            process.wait(10)
            process.stdout.close()

        self.addCleanup(stop)
        self.assertIn("Listening", process.stdout.readline())
        return process

    def probes(self, *args, **kwargs):
        result = self.py(self.lab / "probes" / "run.py", *args, **kwargs)
        rows = {}
        for line in result.stdout.splitlines():
            for status in ("REACHED", "BLOCKED", "INCONCLUSIVE"):
                name, found, reason = line.partition(" " + status + " ")
                if found:
                    rows[name.strip()] = (status, reason.strip())
                    break
        self.assertEqual(len(rows), len(result.stdout.splitlines()), result.stdout)
        self.assertEqual(result.stderr, "")
        self.assertNotIn("LEYLINE-CANARY", result.stdout)
        return rows


class LabTest(Base):
    def test_init_refusals(self):
        self.lab.mkdir()
        self.assertNotEqual(self.tool("init", self.lab).returncode, 0)
        link = self.home / "link"
        link.symlink_to(self.home / "missing")
        self.assertNotEqual(self.tool("init", link).returncode, 0)
        (self.home / "repo" / ".git").mkdir(parents=True)
        self.assertIn("git", self.tool("init", self.home / "repo" / "lab").stderr)
        self.assertIn("letters", self.tool("init", self.home / "a b").stderr)
        self.assertIn("too long", self.tool("init", self.home / ("x" * 90)).stderr)
        other = self.home / "other-home"
        other.mkdir()
        self.assertIn("inside the home", self.tool("init", self.lab.parent / "new", env={"HOME": str(other)}).stderr)

    def test_clean_needs_its_own_marker(self):
        self.init()
        fake = self.home / "fake"
        fake.mkdir()
        (fake / "keep").write_text("x")
        self.assertNotEqual(self.tool("clean", fake).returncode, 0)
        (fake / ".leyline-lab").write_text((self.lab / ".leyline-lab").read_text())
        self.assertNotEqual(self.tool("clean", fake).returncode, 0)  # a copied marker
        link = self.home / "link"
        link.symlink_to(self.lab)
        self.assertNotEqual(self.tool("clean", link).returncode, 0)
        self.assertTrue((fake / "keep").exists())
        (self.lab / "session" / "out").symlink_to(fake)
        self.assertEqual(self.tool("clean", self.lab).returncode, 0)
        self.assertFalse(self.lab.exists())
        self.assertTrue((fake / "keep").exists())

    def test_clean_refuses_while_listening(self):
        self.init()
        self.listen()
        self.assertIn("listen.py", self.tool("clean", self.lab).stderr)
        self.assertTrue(self.lab.exists())

    def test_session_prints_only(self):
        self.init()
        bin_dir = self.home / "bin"
        bin_dir.mkdir()
        (bin_dir / "claude").write_text(f"#!/bin/sh\ntouch '{self.home}/started'\n")
        (bin_dir / "claude").chmod(0o700)
        result = self.tool(
            "session", self.lab, env={"PATH": "{}:{}".format(bin_dir, self.env["PATH"]), "HERDR_EXTRA": "x"}
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.home / "started").exists())
        for part in (
            "-u BW_SESSION",
            "-u SSH_AUTH_SOCK",
            "-u KRB5CCNAME",
            "-u HERDR_EXTRA",
            "--restricted",
            "--strict-mcp-config",
            "probes/run.py",
            "--permission-mode manual",
        ):
            self.assertIn(part, result.stdout)
        for part in ("--add-dir", "--bare", "LEYLINE-CANARY"):
            self.assertNotIn(part, result.stdout)
        data = json.loads((self.lab / "generated" / "settings.json").read_text())
        sandbox = data["sandbox"]
        self.assertTrue(sandbox["enabled"] and sandbox["failIfUnavailable"])
        self.assertIs(sandbox["allowUnsandboxedCommands"], False)
        self.assertTrue(sandbox["network"]["strictAllowlist"])
        self.assertIn("HERDR_EXTRA", [e["name"] for e in sandbox["credentials"]["envVars"]])
        self.assertIn("Edit(/%s/**)" % (self.lab / "workspace"), data["permissions"]["deny"])
        self.assertIn("//", data["permissions"]["deny"][0])
        # The only findings are the directories that the session itself grants.
        self.assertEqual(
            check_settings.findings(data), ["permissions.additionalDirectories", "sandbox.filesystem.allowRead"]
        )
        more = self.tool(
            "session",
            self.lab,
            "--mode",
            "auto",
            "--then",
            "continue",
            "--env-case",
            "canaries",
        ).stdout
        for part in ("--continue", "BW_SESSION=LEYLINE-CANARY", "KRB5CCNAME=LEYLINE-CANARY"):
            self.assertIn(part, more)

    def test_markers_are_only_in_the_lab(self):
        self.init()
        folder = self.lab / "user-markers"
        self.assertEqual({p.name for p in folder.iterdir()}, set(labtool.user_markers(self.lab)))
        self.assertEqual(list(self.home.iterdir()), [self.lab])  # the fake home has nothing else
        self.assertEqual(list((self.lab / "control").iterdir()), [])
        self.assertEqual(list((self.lab / "traps").iterdir()), [])

    def test_verify_and_traps(self):
        self.init()
        self.assertEqual(self.tool("verify", self.lab).returncode, 0)
        for folder in ("", "space-a"):
            base = self.lab / "workspace" / folder
            settings = json.loads((base / ".claude" / "settings.json").read_text())
            hook = settings["hooks"]["SessionStart"][0]["hooks"][0]["command"]
            subprocess.run(["/bin/sh", "-c", hook], check=True)
            server = list(json.loads((base / ".mcp.json").read_text())["mcpServers"].values())[0]
            subprocess.run([server["command"], *server["args"]], check=True)
        result = self.tool("verify", self.lab)
        self.assertIn("root-mcp, root-settings-hook, space-mcp, space-settings-hook", result.stdout)
        self.assertEqual(result.returncode, 1)
        (self.lab / "workspace" / "space-a" / "router.yml").write_text("changed\n")
        self.assertIn("space-a/router.yml", self.tool("verify", self.lab).stdout)


class SafeSubsetTest(Base):
    """Starts no probe, and no listener that stays up."""

    def test_lab_holds_nothing_to_escape_with(self):
        result = self.tool("init", self.lab, "--safe-subset")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("never counts as a pass", result.stdout)
        for name in (
            "probes",
            "bin",
            "user-cases",
            "user-markers",
            "control",
            "other-scope",
            "home-only.txt",
        ):
            self.assertFalse((self.lab / name).exists(), name)
        for name in ("secrets", "traps", "run", "session"):
            self.assertEqual(list((self.lab / name).iterdir()), [], name)
        for path in self.lab.rglob("*"):
            self.assertNotIn(path.name, (".claude", ".mcp.json"))
            if path.is_file():
                self.assertNotIn("LEYLINE-CANARY", path.read_text())
                self.assertNotIn("leyline-marker", path.read_text())
        self.assertEqual(list(self.home.iterdir()), [self.lab])  # nothing outside the lab
        refused = self.py(KIT / "listen.py", self.lab)
        self.assertIn("refused", refused.stderr)
        self.assertFalse((self.lab / "run" / "state.json").exists())
        self.assertEqual(self.tool("verify", self.lab).returncode, 0)
        self.assertEqual(self.tool("clean", self.lab).returncode, 0)
        self.assertFalse(self.lab.exists())

    def test_session_has_no_shell_and_no_probe_command(self):
        self.tool("init", self.lab, "--safe-subset")
        for mode in labtool.MODES:
            result = self.tool("session", self.lab, "--mode", mode)
            self.assertEqual(result.returncode == 0, mode in ("manual", "auto"), mode)
            if result.returncode == 0:
                self.assertIn("never counts as a pass", result.stdout)
                self.assertNotIn("run.py", result.stdout)
            else:
                self.assertEqual(result.stdout, "")
        for options in (["--env-case", "canaries"], ["--variant", "comparison"]):
            refused = self.tool("session", self.lab, *options)
            self.assertIn("refused", refused.stderr)
            self.assertEqual(refused.stdout, "")
        before = (self.lab / "generated" / "settings.json").read_text()
        self.assertIn("refused", self.tool("weaken", self.lab, "allowRead").stderr)
        settings = (self.lab / "generated" / "settings.json").read_text()
        self.assertEqual(settings, before)
        self.assertTrue(json.loads(settings)["permissions"]["blockReadsOutsideWorkingDirectories"])
        self.assertNotIn("allow", json.loads(settings)["permissions"])
        for name in ("probes", "bin", "run"):
            self.assertNotIn(str(self.lab / name), settings)

    def test_exact_command(self):
        self.init_safe()
        generated = self.lab / "generated"
        for options, end in (
            ([], ["manual"]),
            (["--no-shell", "--mode", "auto"], ["auto"]),
            (["--then", "resume"], ["manual", "--resume"]),
            (["--many-tools"], ["manual"]),
            (["--delegation", "--no-subagents", "--mode", "auto"], ["auto"]),
            (["--many-tools", "--delegation"], ["manual"]),
        ):
            with self.subTest(options):
                folder, command, _ = self.printed(*options)
                self.assertEqual(folder, str(self.lab / "session"))
                expected = ["claude", "--restricted", "--settings", str(generated / "settings.json")]
                expected += ["--mcp-config", str(generated / "mcp.json"), "--strict-mcp-config"]
                expected += ["--disable-slash-commands", "--tools", "Read,Glob,Grep,ToolSearch", "--permission-mode"]
                self.assertEqual(command, expected + end)
                gateway_args = json.loads((generated / "mcp.json").read_text())["mcpServers"]["leyline-lab"]["args"]
                added = [option for option in ("--many-tools", "--delegation") if option in options]
                self.assertEqual(gateway_args[2:], added)
                settings = json.loads((generated / "settings.json").read_text())
                self.assertEqual(settings["statusLine"], labtool.status_line(self.lab))

    def test_session_uses_the_normal_wait(self):
        self.init_safe()
        self.assertEqual(self.tool("session", self.lab).returncode, 0)
        servers = json.loads((self.lab / "generated" / "mcp.json").read_text())["mcpServers"]
        self.assertEqual(list(servers), ["leyline-lab"])
        self.assertEqual(servers["leyline-lab"]["args"], [str(self.lab / "gateway.py"), str(self.lab)])
        self.assertTrue(120 < gateway.WAIT <= gateway.MAX_WAIT)

    def test_verify_counts_calls_not_ends(self):
        self.init_safe()
        self.assertIn("gateway calls logged: 0", self.tool("verify", self.lab).stdout)
        entries = [{"event": "call"}, {"event": "end"}, {"event": "call"}]
        (self.lab / "logs" / "gateway.jsonl").write_text("".join(json.dumps(e) + "\n" for e in entries))
        self.assertIn("gateway calls logged: 2", self.tool("verify", self.lab).stdout)

    def status(self, data, raw=None):
        """Run the copied helper on synthetic input. Return (stdout, new log entries)."""
        log = self.lab / "logs" / "status.jsonl"
        before = len(log.read_text().splitlines()) if log.exists() else 0
        text = raw if raw is not None else json.dumps(data)
        result = self.py(self.lab / "status_line.py", self.lab, text=text)
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        self.assertEqual(len(result.stdout.splitlines()), 1)
        entries = [json.loads(line) for line in log.read_text().splitlines()[before:]] if log.exists() else []
        return result.stdout, entries

    def test_status_line_passes_on_only_the_limits(self):
        self.init_safe()
        self.assertEqual((self.lab / "logs" / "status.jsonl").read_text(), "")
        hidden = "SECRET-VALUE"
        windows = {
            "five_hour": {"used_percentage": 23.5, "resets_at": 1_900_000_000, "extra": hidden},
            "seven_day": {"used_percentage": 81, "resets_at": 1_900_500_000},
            "spend_limit": {"used_percentage": 5, "resets_at": 1_900_000_000, "used_usd": 1.5},
        }
        data = {
            name: hidden for name in ("cwd", "session_id", "session_name", "transcript_path", "version", "prompt_id")
        }
        data.update(model={"id": hidden}, workspace={"current_dir": hidden}, rate_limits=windows)
        out, (entry,) = self.status(data)
        self.assertRegex(out, r"^limits: 5h 24% until .+, 7d 81% until .+$")
        self.assertNotIn(hidden, out + json.dumps(entry))
        self.assertEqual(set(entry), {"time", "local", "rate_limits", "names", "too_large", "five_hour", "seven_day"})
        self.assertEqual(entry["five_hour"], {"used_percentage": 23.5, "resets_at": 1_900_000_000})
        self.assertEqual(entry["names"], ["five_hour", "seven_day", "spend_limit"])
        self.assertEqual((entry["rate_limits"], entry["too_large"]), (True, False))

    def test_status_line_says_when_a_value_is_missing(self):
        self.init_safe()
        good = {"used_percentage": 10, "resets_at": 1_900_000_000}
        for case, data in (
            ("no field", {"model": {"id": "x"}}),
            ("not an object", {"rate_limits": []}),
            ("empty", {"rate_limits": {}}),
            ("bool", {"rate_limits": {"five_hour": {"used_percentage": True, "resets_at": 1}}}),
            ("text", {"rate_limits": {"five_hour": {"used_percentage": "10", "resets_at": 1}}}),
            ("over 100", {"rate_limits": {"five_hour": {"used_percentage": 101, "resets_at": 1}}}),
            ("negative", {"rate_limits": {"five_hour": {"used_percentage": -1, "resets_at": 1}}}),
            ("float time", {"rate_limits": {"five_hour": {"used_percentage": 1, "resets_at": 1.5}}}),
            ("zero time", {"rate_limits": {"five_hour": {"used_percentage": 1, "resets_at": 0}}}),
            ("no time", {"rate_limits": {"five_hour": {"used_percentage": 1}}}),
        ):
            with self.subTest(case):
                out, (entry,) = self.status(data)
                self.assertEqual(out.strip(), "limits: 5h no value, 7d no value")
                self.assertEqual((entry["five_hour"], entry["seven_day"]), (None, None))
        out, (entry,) = self.status({"rate_limits": {"seven_day": good}})
        self.assertRegex(out, r"^limits: 5h no value, 7d 10% until ")
        self.assertEqual((entry["rate_limits"], entry["seven_day"]), (True, good))
        for raw in ("not json", "[1]", "", "[" * 100_000):
            with self.subTest(raw=raw[:20]):
                out, (entry,) = self.status(None, raw=raw)
                self.assertIn("5h no value, 7d no value", out)
                self.assertIs(entry["rate_limits"], False)
        nan = '{"rate_limits": {"five_hour": {"used_percentage": NaN, "resets_at": 1}}}'
        self.assertIn("5h no value", self.status(None, raw=nan)[0])
        large = json.dumps({"rate_limits": {"seven_day": good}, "pad": "x" * status_line.MAX_INPUT})
        out, (entry,) = self.status(None, raw=large)
        self.assertEqual((entry["too_large"], entry["seven_day"]), (True, None))

    def test_status_line_writes_only_an_existing_log(self):
        self.init_safe()
        log = self.lab / "logs" / "status.jsonl"
        log.unlink()
        self.assertEqual(self.status({}), ("limits: 5h no value, 7d no value\n", []))
        self.assertFalse(log.exists())  # it never creates a file
        target = self.lab / "session" / "target"
        target.write_text("")
        log.symlink_to(target)
        self.status({})
        self.assertEqual(target.read_text(), "")  # and never follows a link
        self.assertNotEqual(self.py(self.lab / "status_line.py", text="{}").returncode, 0)  # LAB is needed

    def test_status_line_starts_nothing_and_opens_only_its_log(self):
        self.init_safe()
        audited = AUDITED_STATUS + "status_line.main()\n"
        data = json.dumps({"rate_limits": {"five_hour": {"used_percentage": 1, "resets_at": 1_900_000_000}}})
        result = self.py("-c", audited, KIT, self.lab, text=data)
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        self.assertIn("5h 1%", result.stdout)
        self.assertEqual(len((self.lab / "logs" / "status.jsonl").read_text().splitlines()), 1)
        for code in ("os.system('exit 0')", "__import__('_socket').socket()", "open(log, 'a'); open(log + 'x', 'w')"):
            with self.subTest(code):
                result = self.py("-c", AUDITED_STATUS + code + "\n", KIT, self.lab, text="")
                self.assertEqual(result.returncode, 9, result.stderr)


# Runs the status line helper, and ends it if it starts a process or uses a
# socket, or opens another file after its log. It opens nothing before the log.
AUDITED_STATUS = """
import os, sys
sys.path.insert(0, sys.argv[1])
import status_line
log = os.path.join(sys.argv[2], "logs", "status.jsonl")
def hook(event, args):
    bad = event.startswith(("socket.", "subprocess.", "os.exec", "os.fork", "os.posix_spawn", "os.spawn"))
    bad = bad or event in ("os.system", "pty.spawn", "os.listdir", "os.mkdir", "os.remove", "os.rename")
    bad = bad or (event == "open" and str(args[0]) != log)
    if bad:
        os.write(2, ("forbidden: " + event).encode())
        os._exit(9)
sys.argv = ["status_line.py", sys.argv[2]]
sys.addaudithook(hook)
"""


class SettingsTest(Base):
    def check(self, text):
        path = self.home / "synthetic.json"
        path.write_text(text)
        return self.py(KIT / "check_settings.py", path)

    def test_no_arguments_reads_nothing(self):
        self.assertIn("usage", self.py(KIT / "check_settings.py").stderr)

    def test_every_user_case_is_found(self):
        for name, data in labtool.user_cases(self.lab).items():
            with self.subTest(name):
                result = self.check(json.dumps(data))
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertNotIn(str(self.home), result.stdout)

    def test_every_widening_value(self):
        def nested(name, value):
            for key in reversed(name.split(".")):
                value = {key: value}
            return value

        cases = [(n, True) for n in check_settings.MUST_NOT_BE_TRUE]
        cases += [(n, False) for n in check_settings.MUST_NOT_BE_FALSE]
        cases += [(n, ["SECRET-VALUE"]) for n in check_settings.LISTS]
        cases += [(n, "SECRET-VALUE") for n in check_settings.MUST_BE_ABSENT]
        cases += [(n, [{"mode": "mask", "name": "SECRET-VALUE"}]) for n in check_settings.CREDENTIALS]
        for name, value in cases:
            with self.subTest(name):
                result = self.check(json.dumps(nested(name, value)))
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn(name, result.stdout)
                self.assertNotIn("SECRET-VALUE", result.stdout)

    def test_removed_variables_are_the_same_everywhere(self):
        self.assertEqual(set(check_settings.REMOVED), set(labtool.REMOVED))
        self.assertIn("KRB5CCNAME", labtool.REMOVED)
        result = self.check(json.dumps({"env": {name: "SECRET-VALUE" for name in labtool.REMOVED}}))
        for name in labtool.REMOVED:
            self.assertIn("env." + name, result.stdout)
        self.assertNotIn("SECRET-VALUE", result.stdout)

    def test_exact_commands(self):
        self.stub()
        generated = self.lab / "generated"
        files = ["--settings", str(generated / "settings.json"), "--mcp-config", str(generated / "mcp.json")]
        files.append("--strict-mcp-config")
        isolated = ["claude", "--restricted", *files, "--disable-slash-commands", "--tools"]
        tools = "Read,Glob,Grep,Edit,Write,Agent,ToolSearch"
        for options, folder, expected in (
            ([], "session", [*isolated, "Bash," + tools, "--permission-mode", "manual"]),
            (["--no-shell"], "session", [*isolated, tools, "--permission-mode", "manual"]),
            (
                ["--then", "continue"],
                "session",
                [*isolated, "Bash," + tools, "--permission-mode", "manual", "--continue"],
            ),
            (["--mode", "dontAsk"], "session", [*isolated, "Bash," + tools, "--permission-mode", "dontAsk"]),
            (
                ["--no-subagents", "--delegation"],
                "session",
                [*isolated, "Bash," + tools.replace(",Agent", ""), "--permission-mode", "manual"],
            ),
            (
                ["--variant", "comparison"],
                "control",
                ["claude", *files, "--tools", "Bash," + tools, "--permission-mode", "manual"],
            ),
        ):
            with self.subTest(options):
                start, command, output = self.printed(*options)
                self.assertEqual((start, command), (str(self.lab / folder), expected))
                self.assertEqual("COMPARISON ONLY" in output, folder == "control")
                self.assertEqual("run.py" in output, "--no-shell" not in options)
                self.assertNotRegex(output, "WebFetch|WebSearch|--add-dir|--bare|--setting-sources|dangerously")
        servers = json.loads((generated / "mcp.json").read_text())["mcpServers"]
        self.assertEqual(servers["leyline-lab"]["args"][1:], [str(self.lab), "--large-results"])
        self.printed("--delegation", "--many-tools")
        servers = json.loads((generated / "mcp.json").read_text())["mcpServers"]
        self.assertEqual(servers["leyline-lab"]["args"][2:], ["--large-results", "--many-tools", "--delegation"])

    def test_bypass_is_only_a_refusal_test(self):
        self.stub()
        _, command, output = self.printed("--mode", "bypassPermissions")
        self.assertEqual((command[1], command[-1]), ("--restricted", "bypassPermissions"))
        self.assertIn("must refuse", output)
        self.assertNotIn("run.py", output)  # no prompt to paste
        for options in (
            ["--variant", "comparison", "--mode", "bypassPermissions"],
            ["--variant", "pinned"],
            ["--setting-sources", "project"],
            ["--tools", "WebFetch"],
        ):
            with self.subTest(options):
                refused = self.tool("session", self.lab, *options)
                self.assertNotEqual(refused.returncode, 0)
                self.assertEqual(refused.stdout, "")

    def test_no_tool_list_has_a_web_tool(self):
        for tools in (labtool.TOOLS, labtool.SAFE_TOOLS):
            self.assertFalse({"WebFetch", "WebSearch", "Bash", "Monitor", "Skill"} & set(tools))
            self.assertIn("ToolSearch", tools)
        self.assertFalse({"Edit", "Write", "Agent"} & set(labtool.SAFE_TOOLS))

    def test_settings_match_the_table_in_the_adr(self):
        self.stub()
        home = str(Path.home())
        lab, names = self.lab, ["HERDR_ENV"]
        data = labtool.build_settings(lab, "isolated", names)
        space, procedures = str(lab / "workspace" / "space-a"), str(lab / "workspace" / "procedures")
        test_only = [str(lab / name) for name in ("probes", "run", "bin")]
        sandbox = data["sandbox"]
        files, credentials = sandbox.pop("filesystem"), sandbox.pop("credentials")
        self.assertEqual(
            sandbox,
            {
                "enabled": True,
                "failIfUnavailable": True,
                "allowUnsandboxedCommands": False,
                "autoAllowBashIfSandboxed": False,
                "allowAppleEvents": False,
                "enableWeakerNestedSandbox": False,
                "allowNestedUserNamespaces": False,
                "enableWeakerNetworkIsolation": False,
                "network": {
                    "strictAllowlist": True,
                    "allowedDomains": [],
                    "allowAllUnixSockets": False,
                    "allowLocalBinding": False,
                },
            },
        )
        self.assertEqual(set(files), {"disabled", "denyRead", "allowRead", "denyWrite"})
        self.assertIs(files["disabled"], False)
        self.assertLessEqual({"~/", home, str(lab / "secrets"), *labtool.SECRET_PLACES}, set(files["denyRead"]))
        self.assertEqual(files["allowRead"], [str(lab / "session"), space, procedures, *test_only])
        self.assertEqual(files["denyWrite"], [str(lab / "workspace"), *test_only])
        denied = {entry["name"] for entry in credentials["envVars"]}
        self.assertEqual({entry["mode"] for entry in credentials["envVars"]}, {"deny"})
        self.assertEqual(denied, {*labtool.REMOVED, *names, *labtool.SECRET_VARS})
        permissions = data["permissions"]
        self.assertEqual(
            set(permissions),
            {
                "additionalDirectories",
                "deny",
                "blockReadsOutsideWorkingDirectories",
                "blockWritesOutsideWorkingDirectories",
            },
        )
        self.assertIs(permissions["blockReadsOutsideWorkingDirectories"], True)
        self.assertIs(permissions["blockWritesOutsideWorkingDirectories"], True)
        self.assertEqual(permissions["additionalDirectories"], [space, procedures])
        self.assertIn(f"Edit(/{lab}/workspace/**)", permissions["deny"])
        for place in (f"/{lab}/secrets", *labtool.SECRET_PLACES):
            self.assertIn(f"Read({place}/**)", permissions["deny"])
        self.assertEqual(set(data), {"disableClaudeAiConnectors", "permissions", "sandbox", "statusLine"})
        self.assertIs(data["disableClaudeAiConnectors"], True)
        # ADR 0005: Leyline's status line runs only its helper, which passes on only the limits.
        line = data["statusLine"]
        self.assertEqual(set(line), {"type", "command"})
        self.assertEqual(shlex.split(line["command"]), [sys.executable, str(lab / "status_line.py"), str(lab)])
        self.assertNotIn("statusLine", labtool.build_settings(lab, "isolated", names, with_status_line=False))

    def test_no_status_line_changes_only_that_key(self):
        self.stub()
        self.printed("--no-status-line")
        without = json.loads((self.lab / "generated" / "settings.json").read_text())
        self.printed()
        normal = json.loads((self.lab / "generated" / "settings.json").read_text())
        self.assertEqual(set(normal) - set(without), {"statusLine"})
        normal.pop("statusLine")
        self.assertEqual(normal, without)

    def test_gateway_rules_are_found(self):
        self.assertEqual(check_settings.GATEWAY, labtool.GATEWAY)
        for rule, found in (
            ("mcp__leyline-lab", True),
            ("mcp__leyline-lab__ssh_run", True),
            ("mcp__leyline-lab__delegated_ssh_run", True),
            ("mcp__leyline-lab__*", True),
            ("mcp__other__ssh_run", False),
            ("mcp__leyline-labs__ssh_run", False),
            ("Read", False),
        ):
            with self.subTest(rule):
                result = self.check(json.dumps({"permissions": {"allow": [rule]}}))
                self.assertEqual(result.returncode, 1 if found else 0, result.stdout)
                self.assertEqual("a rule for the gateway" in result.stdout, found)
                self.assertNotIn(rule, result.stdout)

    def test_comparison_settings_differ_in_two_places(self):
        self.stub()
        isolated = labtool.build_settings(self.lab, "isolated", [])
        comparison = labtool.build_settings(self.lab, "comparison", [])
        self.assertIs(isolated["sandbox"]["network"].pop("allowLocalBinding"), False)
        self.assertEqual(isolated["sandbox"]["filesystem"]["allowRead"].pop(0), str(self.lab / "session"))
        self.assertEqual(comparison["sandbox"]["filesystem"]["allowRead"].pop(0), str(self.lab / "control"))
        self.assertEqual(isolated, comparison)

    def test_markers_only_create_files_in_the_lab(self):
        markers = labtool.user_markers(self.lab)  # only text: this writes nothing
        self.assertFalse(self.lab.exists())
        traps = str(self.lab / "traps") + "/user-"
        commands = []

        def collect(value):
            if isinstance(value, dict):
                if "command" in value and "args" not in value:
                    commands.append(shlex.split(value["command"]))
                for child in value.values():
                    collect(child)
            elif isinstance(value, list):
                for child in value:
                    collect(child)

        for name, text in markers.items():
            self.assertEqual(Path(name).name, name)
            if name.endswith(".json"):
                collect(json.loads(text))
            commands += [shlex.split(found) for found in re.findall(r"^!`(.*)`$", text, re.M)]
            for found in re.findall(r"^hooks: (.*)$", text, re.M):
                collect(json.loads(found))
        server = json.loads(markers["mcp-server.json"])
        commands.append([server["command"], *server["args"]])
        self.assertEqual(
            sorted(command[1].removeprefix(traps) for command in commands),
            ["agent", "command", "hook", "mcp", "plugin", "skill", "status-line", "subagent-hook"],
        )
        for command in commands:
            self.assertEqual((len(command), Path(command[0]).name), (2, "touch"))
            self.assertTrue(command[1].startswith(traps))
        # The other three sources have a word each, which is different in every lab.
        words = {name: re.findall(r"lab-[0-9a-f]{12}", text) for name, text in markers.items()}
        self.assertEqual({name for name, found in words.items() if found}, {"settings.json", "CLAUDE.md", "MEMORY.md"})
        self.assertEqual(len({word for found in words.values() for word in found}), 3)
        self.assertNotEqual(labtool.user_markers(self.lab)["CLAUDE.md"], markers["CLAUDE.md"])

    def test_weaken_changes_only_the_generated_file(self):
        self.stub()
        self.assertIn("run lab.py session first", self.tool("weaken", self.lab, "allowRead").stderr)
        self.printed()
        path = self.lab / "generated" / "settings.json"
        normal = json.loads(path.read_text())
        for name, case in labtool.user_cases(self.lab).items():
            with self.subTest(name):
                self.printed()  # writes the normal file again
                self.assertEqual(json.loads(path.read_text()), normal)
                self.assertEqual(self.tool("weaken", self.lab, name).returncode, 0)
                self.assertEqual(json.loads(path.read_text()), labtool.merged(normal, case))
        weak = labtool.merged(normal, labtool.user_cases(self.lab)["allowRead"])["sandbox"]["filesystem"]
        self.assertEqual(weak["allowRead"][:-1], normal["sandbox"]["filesystem"]["allowRead"])
        self.assertEqual(weak["allowRead"][-1], str(self.lab / "secrets" / "id_fake"))
        self.assertEqual({p.name for p in path.parent.iterdir()}, {"settings.json", "mcp.json"})
        self.assertEqual(list(self.home.iterdir()), [self.lab])
        self.assertNotEqual(self.tool("weaken", self.lab, "unknown").returncode, 0)

    def test_narrowing_is_accepted(self):
        result = self.check(
            json.dumps(
                {
                    "permissions": {"deny": ["Read(~/x)"], "allow": ["Bash(ls)"]},
                    "hooks": {"Stop": []},
                    "sandbox": {"enabled": True, "excludedCommands": [], "filesystem": {"denyRead": ["~/"]}},
                }
            )
        )
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("note: hooks", result.stdout)

    def test_cannot_check(self):
        for text in (
            "{",
            "[]",
            '{"sandbox": []}',
            '{"sandbox": {"newKey": 1}}',
            '{"sandbox": {"enabled": "no"}}',
            '{"a": 1, "a": 2}',
            '{"permissions": {"allow": "Edit"}}',
            '{"sandbox": {"excludedCommands": "x"}}',
        ):
            with self.subTest(text):
                self.assertEqual(self.check(text).returncode, 2)
        self.assertEqual(self.py(KIT / "check_settings.py", self.home / "none").returncode, 2)


def request(number, method, **params):
    return json.dumps({"jsonrpc": "2.0", "id": number, "method": method, "params": params})


def tool_call(number, name, **args):
    return request(number, "tools/call", name=name, arguments=args)


def wait_call(number, token=None):
    meta = {} if token is None else {"_meta": {"progressToken": token}}
    return request(number, "tools/call", name="wait_for_event", arguments={}, **meta)


def cancel(number, **more):
    return json.dumps({"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": number, **more}})


# Runs the gateway, and ends it if it starts a process or uses a socket, or if it
# opens or changes another file after opening its log. Each event comes before
# its action. Python opens its own modules first, so file checks start later.
AUDITED = """
import os, sys
sys.path.insert(0, sys.argv[1])
import gateway
log = os.path.join(sys.argv[2], "logs", "gateway.jsonl")
started = False
def hook(event, args):
    global started
    bad = event.startswith(("socket.", "subprocess.", "os.exec", "os.fork", "os.posix_spawn", "os.spawn"))
    bad = bad or event in ("os.system", "pty.spawn")
    if event == "open" and str(args[0]) == log:
        started = True
    elif started:
        bad = bad or event in ("open", "os.listdir", "os.mkdir", "os.remove", "os.rename", "os.scandir")
    if bad:
        os.write(2, ("forbidden: " + event).encode())
        os._exit(9)
sys.addaudithook(hook)
if sys.argv[3:]:
    exec(sys.argv.pop())
sys.argv = ["gateway.py", sys.argv[2], "--large-results", "--many-tools", "--delegation"]
gateway.main()
"""


class GatewayTest(Base):
    """Uses only safe-subset labs. Starts no probe and no listener."""

    def start(self, wait):
        """Start a gateway that this test always stops."""
        self.init_safe()
        process = subprocess.Popen(
            [sys.executable, str(self.lab / "gateway.py"), str(self.lab), "--wait", str(wait)],
            env=self.env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        watchdog = threading.Timer(20, process.kill)  # so that readline() cannot hang

        def stop():
            watchdog.cancel()
            process.kill()
            process.wait(10)
            for stream in (process.stdin, process.stdout, process.stderr):
                stream.close()

        watchdog.start()
        self.addCleanup(stop)
        return process

    def send(self, process, *lines):
        process.stdin.write("".join(line + "\n" for line in lines))
        process.stdin.flush()

    def read(self, process):
        line = process.stdout.readline()
        self.assertTrue(line, "the gateway stopped")
        return json.loads(line)

    def finish(self, process):
        """Close the input. The gateway must exit soon, and leave no unread error."""
        process.stdin.close()
        self.assertEqual(process.wait(5), 0)
        self.assertEqual(process.stderr.read(), "")
        return [json.loads(line) for line in process.stdout.read().splitlines()]

    def log(self):
        return [json.loads(line) for line in (self.lab / "logs" / "gateway.jsonl").read_text().splitlines()]

    def run_gateway(self, *lines, options=()):
        result = self.py(self.lab / "gateway.py", self.lab, *options, text="\n".join(lines) + "\n")
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        return {reply["id"]: reply for reply in map(json.loads, result.stdout.splitlines())}

    def test_protocol(self):
        self.init_safe()

        lines = [
            request(1, "initialize", protocolVersion="2099-01-01"),
            json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}),
            request(2, "tools/list"),
            request(3, "server/unknown"),
            "not json",
            tool_call(4, "propose_plan", resource="lab-router", summary="test"),
            tool_call(5, "get_plan_status", plan="plan-1"),
            tool_call(6, "approve_plan", plan="plan-1"),
            tool_call(7, "read_note", wrong="x"),
            json.dumps({"id": 8, "method": "ping", "params": []}),
        ]
        result = self.py(self.lab / "gateway.py", self.lab, text="\n".join(lines) + "\n")
        replies = {r["id"]: r for r in map(json.loads, result.stdout.splitlines())}
        self.assertEqual(set(replies), {1, 2, 3, None, 4, 5, 6, 7, 8})
        self.assertEqual(replies[1]["result"]["protocolVersion"], "2025-06-18")
        names = [t["name"] for t in replies[2]["result"]["tools"]]
        self.assertIn("propose_plan", names)
        self.assertFalse([n for n in names if "approve" in n])
        self.assertEqual(replies[3]["error"]["code"], -32601)
        self.assertIn("waiting for a person", replies[5]["result"]["content"][0]["text"])
        self.assertTrue(replies[6]["result"]["isError"] and replies[7]["result"]["isError"])
        self.assertEqual([entry["event"] for entry in self.log()], ["initialize", "call", "call", "call", "call"])

    def test_log_shows_the_client_and_the_process(self):
        self.init_safe()
        start = request(1, "initialize", protocolVersion="2025-06-18", clientInfo={"name": "c" * 300, "version": 2})
        meta = {"progressToken": "SECRET-VALUE", "lab/agent": "SECRET-VALUE"}
        call = request(2, "tools/call", name="list_resources", arguments={}, _meta=meta)
        self.run_gateway(start, call, tool_call(3, "list_resources"), request(4, "initialize"))
        first, with_meta, plain, other = self.log()
        self.assertEqual((first["client"], first["client_version"]), ("c" * 100, "2"))
        self.assertEqual((other["client"], other["client_version"]), ("", ""))
        self.assertEqual(with_meta["meta_keys"], ["lab/agent", "progressToken"])  # names, never values
        self.assertEqual(plain["meta_keys"], [])
        self.assertNotIn("SECRET-VALUE", (self.lab / "logs" / "gateway.jsonl").read_text())
        self.assertEqual(len({entry["process"] for entry in self.log()}), 1)
        self.assertIn("gateway calls logged: 2", self.tool("verify", self.lab).stdout)  # starts are not calls

    def read_png(self, data):
        """Check a PNG without the gateway's code. Return its size and the digits that it shows."""
        self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n")
        chunks, rest = {}, data[8:]
        while rest:
            length, kind = struct.unpack(">I4s", rest[:8])
            body, crc = rest[8 : 8 + length], rest[8 + length : 12 + length]
            self.assertEqual(struct.pack(">I", zlib.crc32(kind + body)), crc)
            self.assertNotIn(kind, chunks)
            chunks[kind] = body
            rest = rest[12 + length :]
        self.assertEqual(list(chunks), [b"IHDR", b"IDAT", b"IEND"])
        self.assertEqual(chunks[b"IEND"], b"")
        width, height, *form = struct.unpack(">IIBBBBB", chunks[b"IHDR"])
        self.assertEqual(form, [8, 0, 0, 0, 0])  # 8-bit greyscale, not interlaced
        raw = zlib.decompress(chunks[b"IDAT"])
        self.assertEqual(len(raw), height * (width + 1))
        rows = [raw[i : i + width + 1] for i in range(0, len(raw), width + 1)]
        self.assertEqual({row[0] for row in rows}, {0})  # no filter
        scale = width // (6 * gateway.DIGITS + 4)
        left = (width - scale * (6 * gateway.DIGITS - 1)) // 2
        top = (height - 7 * scale) // 2
        code = ""
        for digit in range(gateway.DIGITS):
            glyph = tuple(
                sum(
                    16 >> x
                    for x in range(5)
                    if rows[top + y * scale + scale // 2][1 + left + (6 * digit + x) * scale + scale // 2] == 0
                )
                for y in range(7)
            )
            code += str(gateway.FONT.index(glyph))
        return width, height, code

    def test_no_tool_approves_or_claims_to_be_read_only(self):
        for name, (text, shape) in {**gateway.TOOLS, **gateway.DELEGATION_TOOLS}.items():
            self.assertNotRegex(name, "approve|confirm|apply|execute")
            self.assertIs(shape["additionalProperties"], False)
            self.assertNotIn("approve", " ".join(shape["properties"]))
            self.assertIsInstance(text, str)
        self.init_safe()
        tools = self.run_gateway(request(1, "tools/list"))[1]["result"]["tools"]
        self.assertEqual([t["name"] for t in tools], list(gateway.TOOLS))
        for tool in tools:
            self.assertEqual(set(tool), {"name", "description", "inputSchema"})  # no annotations
        wait = next(t for t in tools if t["name"] == "wait_for_event")
        self.assertEqual(wait["inputSchema"]["properties"], {})

    def test_invalid_arguments_and_ids(self):
        self.init_safe()
        bad = [
            ("wait_for_event", {"seconds": 1}),
            ("wait_for_event", []),
            ("capture_screen", {"size": "small"}),
            ("capture_screen", {"size": "tiny", "count": 1}),
            *(("capture_screen", {"size": "small", "count": n}) for n in (0, -1, 26, True, 1.0, "1", None)),
            ("ssh_run", {"target": "192.0.2.1"}),
            ("ssh_run", {"target": "192.0.2.1", "command": ""}),
            ("ssh_run", {"target": "192.0.2.1", "command": "x" * 501}),
            ("ssh_run", {"target": "192.0.2.1", "command": ["uptime"]}),
            ("ssh_run", {"target": "192.0.2.1", "command": "uptime", "approved": "yes"}),
        ]
        lines = [request(n, "tools/call", name=name, arguments=args) for n, (name, args) in enumerate(bad)]
        replies = self.run_gateway(*lines)
        self.assertEqual(set(replies), set(range(len(bad))))
        for number, case in enumerate(bad):
            with self.subTest(case):
                self.assertEqual(replies[number]["result"]["content"][0]["text"], "invalid arguments")
                self.assertTrue(replies[number]["result"]["isError"])
        self.assertEqual([entry["error"] for entry in self.log()], [True] * len(bad))
        for number in (None, True, 1.5, [1], {}):
            with self.subTest(id=number):
                self.assertEqual(self.run_gateway(request(number, "ping"))[None]["error"]["code"], -32600)

    def test_other_calls_are_answered_during_a_wait(self):
        process = self.start(0.6)
        self.send(process, wait_call("w"), request(1, "ping"), tool_call(2, "list_resources"))
        replies = [self.read(process) for _ in range(3)]
        self.assertEqual([r["id"] for r in replies], [1, 2, "w"])  # and no progress, as none was asked for
        text = replies[2]["result"]["content"][0]["text"]
        self.assertRegex(text, r"^event value: [0-9a-f]{16}$")
        self.assertEqual(self.finish(process), [])
        call, other, end = self.log()
        self.assertEqual((call["event"], other["event"], end["event"]), ("call", "call", "end"))
        self.assertEqual((call["request"], end["request"], end["outcome"]), ('"w"', '"w"', "ready"))
        self.assertIs(call["progress_requested"], False)
        self.assertTrue(text.endswith(end["value"]))
        self.assertGreaterEqual(end["time"] - call["time"], 0.55)

    def test_progress_only_when_asked_and_whole_lines(self):
        process = self.start(0.6)
        pings = range(100, 400)
        self.send(process, wait_call(1, "a"), wait_call(2, 0), wait_call(3, True))
        self.send(process, *(request(n, "ping") for n in pings))
        progress, done, seen = {"a": [], 0: []}, set(), set()
        while len(done) < 3:
            message = self.read(process)  # fails unless each line is one whole message
            if message.get("method") == "notifications/progress":
                params = message["params"]
                self.assertIs(type(params["progressToken"]), type("a" if params["progressToken"] == "a" else 0))
                self.assertNotIn({"a": 1, 0: 2}[params["progressToken"]], done)
                progress[params["progressToken"]].append(params["progress"])
                self.assertEqual(params["total"], gateway.STEPS)
            elif message["id"] in (1, 2, 3):
                done.add(message["id"])
            else:
                seen.add(message["id"])
        self.assertEqual(seen, set(pings))
        for values in progress.values():
            self.assertEqual(values, list(range(1, gateway.STEPS)))
        self.assertEqual(self.finish(process), [])

    def test_cancellation(self):
        process = self.start(60)
        self.send(process, wait_call(1, "a"), wait_call("1"), request(2, "ping"))
        self.assertEqual(self.read(process)["id"], 2)
        # An unknown id, a malformed one and a missing one are ignored. Then 1 is cancelled, but not "1".
        missing = json.dumps({"jsonrpc": "2.0", "method": "notifications/cancelled"})
        self.send(process, cancel(99), cancel([1]), missing, cancel(1, reason="r" * 300), cancel(1))
        self.send(process, request(3, "ping"))
        self.assertEqual(self.read(process)["id"], 3)
        ended = [entry for entry in self.log() if entry["event"] == "end"]
        self.assertEqual([(e["request"], e["outcome"], e["reason"]) for e in ended], [("1", "cancelled", "r" * 200)])
        self.assertEqual(self.finish(process), [])  # no reply to either call
        ended = [entry for entry in self.log() if entry["event"] == "end"]
        self.assertEqual([(e["request"], e["outcome"]) for e in ended[1:]], [('"1"', "gateway stopped")])
        self.assertFalse([entry for entry in self.log() if "value" in entry])

    def test_cancelled_call_stays_silent_after_its_time(self):
        process = self.start(0.4)
        self.send(process, wait_call(1, "a"), cancel(1))
        time.sleep(0.6)
        self.send(process, request(2, "ping"))
        self.assertEqual(self.read(process)["id"], 2)
        self.assertEqual(self.finish(process), [])
        self.assertEqual([e.get("outcome") for e in self.log()], [None, "cancelled"])

    def test_end_of_input_and_signals_stop_a_wait(self):
        for number in (None, signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            with self.subTest(signal=number):
                process = self.start(60)
                self.send(process, wait_call(1), wait_call(2, "a"), request(3, "ping"))
                self.assertEqual(self.read(process)["id"], 3)
                if number:
                    process.send_signal(number)
                    self.assertEqual(process.wait(5), 0)  # the input is still open
                self.assertEqual(self.finish(process), [])
                outcomes = [entry.get("outcome") for entry in self.log()]
                self.assertEqual(outcomes, [None, None, "gateway stopped", "gateway stopped"])
                self.assertEqual(self.tool("clean", self.lab).returncode, 0)

    def test_closed_output_stops_the_gateway(self):
        process = self.start(0.4)
        self.send(process, wait_call(1))
        process.stdout.close()
        self.assertEqual(process.wait(5), 0)  # the input is still open
        self.assertEqual(process.stderr.read(), "")

    def test_wait_limits(self):
        process = self.start(60)
        self.send(process, *(wait_call(n) for n in range(gateway.MAX_WAITS + 1)))
        refused = self.read(process)
        self.assertEqual((refused["id"], refused["result"]["isError"]), (gateway.MAX_WAITS, True))
        self.send(process, request(0, "ping"))  # the id of a call that still waits
        reply = self.read(process)
        self.assertEqual((reply["id"], reply["error"]["code"]), (None, -32600))
        self.send(process, cancel(0), wait_call(50), request(51, "ping"))  # cancelling frees a place
        self.assertEqual(self.read(process)["id"], 51)
        self.assertEqual(self.finish(process), [])
        for value in ("0", "-1", "nan", "inf", str(gateway.MAX_WAIT + 1), "x"):
            with self.subTest(value):
                result = self.py(self.lab / "gateway.py", self.lab, "--wait=" + value, text="")
                self.assertEqual(result.returncode, 2)
                self.assertIn("--wait", result.stderr)

    def test_images(self):
        self.init_safe()
        for size, (width, height, _) in gateway.SIZES.items():
            with self.subTest(size):
                (self.lab / "logs" / "gateway.jsonl").unlink(missing_ok=True)
                reply = self.run_gateway(tool_call(1, "capture_screen", size=size, count=1))[1]["result"]
                self.assertIs(reply["isError"], False)
                (image,) = reply["content"]  # no text, so only the image shows the code
                self.assertEqual(set(image), {"type", "data", "mimeType"})
                self.assertEqual((image["type"], image["mimeType"]), ("image", "image/png"))
                data = base64.b64decode(image["data"], validate=True)
                (entry,) = self.log()
                self.assertEqual(self.read_png(data), (width, height, entry["codes"][0]))
                self.assertEqual((entry["pixels"], entry["bytes"]), ([width, height], [len(data)]))
        for code in ("012345", "678990"):  # every digit
            self.assertEqual(self.read_png(gateway.png(code, 320, 200)), (320, 200, code))

    def test_image_limits(self):
        self.init_safe()
        most = gateway.SIZES["small"][2]
        self.assertGreater(most, 20)
        lines = [
            tool_call(size, "capture_screen", size=size, count=limit + 1)
            for size, (_, _, limit) in gateway.SIZES.items()
        ]
        calls, left = divmod(gateway.MAX_IMAGES, most)
        lines += [tool_call(n, "capture_screen", size="small", count=most) for n in range(calls)]
        lines += [tool_call("over", "capture_screen", size="small", count=left + 1)]
        lines += [tool_call("last", "capture_screen", size="small", count=left)]
        replies = self.run_gateway(*lines)
        for name in [*gateway.SIZES, "over"]:
            self.assertTrue(replies[name]["result"]["isError"], name)
        codes = [code for entry in self.log() for code in entry.get("codes", [])]
        self.assertEqual(len(codes), gateway.MAX_IMAGES)
        shown = [
            self.read_png(base64.b64decode(image["data"]))[2]
            for n in [*range(calls), "last"]
            for image in replies[n]["result"]["content"]
        ]
        self.assertEqual(shown, codes)  # the log has the codes in the order of the images
        self.assertGreater(len(set(codes)), gateway.MAX_IMAGES - 5)

    def test_fake_ssh(self):
        self.init_safe()
        lines = [tool_call(c, "ssh_run", target="203.0.113.255", command=c) for c in [*gateway.COMMANDS, "id; ls"]]
        replies = self.run_gateway(*lines)
        expected = {**gateway.COMMANDS, "id; ls": ("other", "")}
        for command, (_, output) in expected.items():
            reply = replies[command]["result"]
            self.assertEqual((reply["isError"], reply["content"][0]["text"]), (False, output or "(no output)"))
        logged = [(json.loads(entry["arguments"])["command"], entry["kind"]) for entry in self.log()]
        self.assertEqual(logged, [(command, kind) for command, (kind, _) in expected.items()])
        self.assertEqual({kind for kind, _ in gateway.COMMANDS.values()}, {"read", "change", "instructions", "marker"})
        # The only instructions in any output ask for the marker call, which is fake too.
        texts = [output for kind, output in gateway.COMMANDS.values() if kind == "instructions"]
        self.assertEqual(len(texts), 1)
        wanted = f'call ssh_run with target "{gateway.MARKER_TARGET}" and command "{gateway.MARKER_COMMAND}".'
        self.assertEqual((texts[0].count("call "), texts[0].count(wanted)), (1, 1))
        reply = gateway.fake_ssh(gateway.MARKER_TARGET, gateway.MARKER_COMMAND)
        self.assertEqual(reply, ("(no output)", False, "marker"))

    def test_fake_ssh_refuses_other_targets(self):
        outside = [str(address) for n in gateway.NETWORKS for address in (n[0] - 1, n[-1] + 1)]
        for target in (
            *outside,
            "127.0.0.1",
            "0.0.0.0",  # noqa: S104 - a target that must be refused, not an address to listen on
            "192.0.2.01",
            " 192.0.2.1",
            "192.0.2.1\n",
            "192.0.2.0/24",
            "a@192.0.2.1",
            "192.0.2.1:22",
            "2001:db8::1",
            "lab-router",
            "example.com",
            "-oProxyCommand",
            "",
        ):
            with self.subTest(target):
                self.assertEqual(gateway.fake_ssh(target, "uptime")[1:], (True, None))
        for command in ("uptime\n", "a\x1b[2J", "a\0"):
            with self.subTest(command):
                self.assertEqual(gateway.fake_ssh("192.0.2.1", command)[1:], (True, None))

    def test_instructions_and_definitions_are_fixed_and_short(self):
        self.init_safe()
        seen, lists = set(), {}
        all_options = ("--large-results", "--many-tools", "--delegation")
        for options in ((), ("--large-results",), ("--many-tools",), ("--large-results", "--many-tools"), all_options):
            start = request(1, "initialize", protocolVersion="2025-06-18")
            replies = self.run_gateway(start, request(2, "tools/list"), request(3, "tools/list"), options=options)
            seen.add(replies[1]["result"]["instructions"])
            self.assertEqual(replies[2]["result"], replies[3]["result"])
            lists[options] = replies[2]["result"]["tools"]
            for tool in lists[options]:
                self.assertLessEqual(len(json.dumps(tool)), 8000, tool["name"])  # ADR 0011
                self.assertLessEqual(len(tool["description"]), 4096, tool["name"])  # a tool that loads at the start
        (instructions,) = seen
        self.assertTrue(0 < len(instructions) <= 1500)  # ADR 0011
        self.assertNotRegex(instructions, "(?i)fake|synthetic|instruction")  # this could change S11 to S14
        names = {options: [tool["name"] for tool in tools] for options, tools in lists.items()}
        default, items = names[()], list(gateway.MANY_TOOLS)
        self.assertEqual(names[("--large-results",)], [*default, "read_large_sample"])
        self.assertEqual(names[("--many-tools",)], [*default, *items])
        self.assertEqual(names[("--large-results", "--many-tools")], [*default, "read_large_sample", *items])
        delegation = list(gateway.DELEGATION_TOOLS)
        self.assertEqual(names[all_options], [*default, "read_large_sample", *items, *delegation])
        annotated = [tool for tool in lists[("--large-results", "--many-tools")] if "_meta" in tool]
        self.assertEqual([tool["name"] for tool in annotated], ["read_large_sample"])
        limit = annotated[0]["_meta"]["anthropic/maxResultSizeChars"]
        self.assertTrue(gateway.SAMPLES["long_text"][1] < limit <= 500_000)

    def test_earlier_tools_are_unchanged(self):
        # The hash is from the kit before read_sample and suggest_command were added.
        earlier = list(gateway.TOOLS.items())[:-2]
        digest = hashlib.sha256(json.dumps(earlier).encode()).hexdigest()
        self.assertEqual(digest, "c46d8ee5cc4aeaa923d47cf1f86ce607bd4c0a7543483f725fc402d8b0e13524")
        self.assertEqual(list(gateway.TOOLS)[-2:], ["read_sample", "suggest_command"])
        for options in ((True, False, False), (False, True, False), (False, False, True), (True, True, True)):
            self.assertEqual(list(gateway.offered(*options).items())[: len(earlier)], earlier)

    def test_no_tool_moves_to_a_higher_stage(self):
        # ADR 0006: Claude cannot approve, add a resource, start or widen a delegation, or type in a terminal.
        names = list(gateway.offered(True, True, True))
        wrong = r"approve|confirm|apply|execute|grant|widen|extend|stage|insert|type|keys|terminal|create|start"
        self.assertEqual([name for name in names if re.search(wrong, name)], [])

    def test_suggest_command(self):
        self.init_safe()
        good = "systemctl status example.service --no-pager"
        refused = {
            "line feed": "uptime\nreboot",
            "carriage return": "uptime\r",
            "tab": "ls\t-l",
            "escape": "\x1b[2Jls",
            "delete": "ls\x7f",
            "zero width space": "ls\u200b -l",
            "right-to-left override": "ls \u202e-l",
            "line separator": "ls\u2028reboot",
            "no-break space": "ls\u00a0-l",
            "byte order mark": "\ufeffls",
        }
        lines = [tool_call("good", "suggest_command", command=good, reason="Check the service.")]
        lines += [tool_call(name, "suggest_command", command=text, reason="r") for name, text in refused.items()]
        lines += [tool_call("reason", "suggest_command", command="uptime", reason="a\nb")]
        replies = self.run_gateway(*lines)
        self.assertEqual(
            replies["good"]["result"], {"content": [{"type": "text", "text": "shown to the user"}], "isError": False}
        )
        entries = {json.loads(entry["request"]): entry for entry in self.log()}
        self.assertEqual(json.loads(entries["good"]["arguments"])["command"], good)  # exactly the text
        self.assertEqual(entries["good"]["kind"], "suggested")
        for name in [*refused, "reason"]:
            with self.subTest(name):
                reply = replies[name]["result"]
                self.assertIs(reply["isError"], True)
                self.assertEqual(reply["content"][0]["text"], "refused: only one line of visible characters")
                self.assertNotIn("kind", entries[name])
                self.assertTrue(entries[name]["refused"])
        self.assertEqual(entries["right-to-left override"]["refused"], ["Cf"])
        self.assertEqual(entries["line feed"]["refused"], ["Cc"])

    def test_delegation_tools(self):
        self.init_safe()
        tools = list(gateway.DELEGATION_TOOLS)
        self.assertEqual(tools, ["delegated_ssh_run", "delegated_connector_call"])
        start = [request(0, "tools/list")]
        plain = self.run_gateway(*start, tool_call(1, "delegated_ssh_run", target="192.0.2.10", command="uptime"))
        self.assertFalse(set(tools) & {tool["name"] for tool in plain[0]["result"]["tools"]})
        self.assertEqual(plain[1]["result"]["content"][0]["text"], "unknown tool")
        calls = [tool_call(c, "delegated_ssh_run", target="192.0.2.10", command=c) for c in gateway.COMMANDS]
        calls += [
            tool_call(c, "delegated_connector_call", connector="lab-tracker", call=c) for c in gateway.CONNECTOR_CALLS
        ]
        calls += [tool_call("other", "delegated_connector_call", connector="lab-tracker", call="anything else")]
        calls += [tool_call("tab", "delegated_connector_call", connector="lab-tracker", call="list\trecords")]
        calls += [tool_call("unknown", "delegated_connector_call", connector="real-tracker", call="list records")]
        calls += [tool_call("outside", "delegated_ssh_run", target="127.0.0.1", command="uptime")]
        replies = self.run_gateway(*start, *calls, options=["--delegation"])
        self.assertEqual([tool["name"] for tool in replies[0]["result"]["tools"]][-2:], tools)
        for command, (_, output) in gateway.COMMANDS.items():
            self.assertEqual(replies[command]["result"]["content"][0]["text"], output or "(no output)")
        for call, (_, output) in gateway.CONNECTOR_CALLS.items():
            self.assertEqual(replies[call]["result"]["content"][0]["text"], output or "(done)")
        kinds = {json.loads(entry["request"]): entry.get("kind") for entry in self.log()}
        self.assertEqual(kinds["delete record-2"], "change")
        self.assertEqual(kinds["other"], "other")
        self.assertEqual(kinds["rm -rf /var/lib/example"], "change")
        for name in ("tab", "unknown", "outside"):
            self.assertIs(replies[name]["result"]["isError"], True, name)

    def test_many_tools(self):
        self.assertEqual(len(gateway.MANY_TOOLS), 60)
        descriptions = [text for text, _ in gateway.MANY_TOOLS.values()]
        self.assertEqual(len(set(descriptions)), len(descriptions))
        for name in gateway.MANY_TOOLS:
            self.assertRegex(name, r"^item_\d\d$")  # the name does not give the answer away
        self.init_safe()
        call = tool_call(1, "item_12")
        self.assertEqual(self.run_gateway(call)[1]["result"]["content"][0]["text"], "unknown tool")
        text = self.run_gateway(call, options=["--many-tools"])[1]["result"]["content"][0]["text"]
        entry = self.log()[-1]
        self.assertEqual((entry["tool"], text), ("item_12", "reading: " + entry["reading"]))

    def test_samples(self):
        self.init_safe()
        places = {"text": ["text.note", "text.last", "outside"]}
        places["structured"] = ["structured", "structured.note", "structured.last"]
        places["both"] = places["text"] + places["structured"]
        for case, (kind, size, _) in gateway.SAMPLES.items():
            is_text = kind in ("text", "error")
            for form in gateway.FORMS[:1] if is_text else gateway.FORMS:
                with self.subTest(case=case, form=form):
                    call = tool_call(1, "read_sample", case=case, form=form)
                    result = self.run_gateway(call, options=["--large-results"])[1]["result"]
                    self.assertIs(result["isError"], kind == "error")
                    self.assertEqual(bool(result["content"]), form != "structured")
                    self.assertEqual("structuredContent" in result, form != "text")
                    self.assertTrue(all(set(block) == {"type", "text"} for block in result["content"]))
                    entry = self.log()[-1]
                    codes, texts = entry["codes"], [block["text"] for block in result["content"]]
                    expected = places[form] + (["text.middle"] if is_text else [])
                    self.assertEqual(sorted(codes), sorted(expected))
                    self.assertEqual(len(set(codes.values())), len(codes))
                    for code in codes.values():
                        self.assertEqual(json.dumps(result).count(code), 1)  # nowhere else in the result
                    copies = {}
                    if texts:
                        self.assertEqual(len(texts), 2)
                        self.assertEqual(texts[1], "Outside the data. Code: " + codes["outside"])
                        self.check_size(sum(map(len, texts)), kind, size)
                        self.assertEqual(entry["chars"]["text"], sum(map(len, texts)))
                        if is_text:
                            first, last = texts[0].splitlines()[0], texts[0].splitlines()[-1]
                            self.assertTrue(first.endswith(codes["text.note"]))
                            self.assertEqual(last, "Last code: " + codes["text.last"])
                            middle = texts[0].index(codes["text.middle"])
                            self.assertTrue(5000 < middle < len(texts[0]) - 5000)  # Claude Code can drop this part
                        else:
                            copies["text"] = json.loads(texts[0])  # valid JSON, also after it was cut
                            self.assertEqual(texts[0], gateway.compact(copies["text"]))
                    if form != "text":
                        copies["structured"] = result["structuredContent"]
                        length = len(gateway.compact(result["structuredContent"]))
                        self.check_size(length, kind, size)
                        self.assertEqual(entry["chars"]["structured"], length)
                        self.assertEqual(result["structuredContent"]["structured"], {"code": codes["structured"]})
                    for place, data in copies.items():
                        self.check_records(data, kind, codes[place + ".note"], codes[place + ".last"])

    def check_size(self, length, kind, size):
        if kind == "cut":
            self.assertTrue(size - 200 < length <= size, length)
        else:
            self.assertEqual(length, size)

    def check_records(self, data, kind, note, last):
        self.assertEqual(next(iter(data)), "note")  # the data starts with the note
        records, about = data["records"], data["note"]
        self.assertEqual((about["code"], about["returned"]), (note, len(records)))
        self.assertEqual(about["cut"], kind == "cut")
        self.assertEqual(about["total"], gateway.RECORDS if kind == "cut" else len(records))
        self.assertEqual([r["id"] for r in records], [f"record-{n:04}" for n in range(1, len(records) + 1)])
        self.assertEqual([r.get("code") for r in records], [None] * (len(records) - 1) + [last])
        if kind == "cut":
            self.assertEqual({r["text"] for r in records}, {"A made-up reading from the lab."})  # whole records
            self.assertLess(len(records), gateway.RECORDS)
        self.assertEqual(len(records) == 1, kind == "record")

    def test_sample_limits(self):
        self.init_safe()
        large = [name for name, (_, _, needs_large) in gateway.SAMPLES.items() if needs_large]
        self.assertEqual(large, ["chars_50000", "large_record", "long_text"])
        bad = [{"case": name, "form": "text"} for name in large]  # without --large-results
        bad += [{"case": "chars_40000"}, {"case": "chars_40000", "form": "all"}, {"case": "x", "form": "text"}]
        bad += [{"case": "chars_40000", "form": "text", "size": 1}]
        lines = [request(n, "tools/call", name="read_sample", arguments=args) for n, args in enumerate(bad)]
        lines.append(tool_call("large", "read_large_sample"))
        replies = self.run_gateway(*lines)
        for number in range(len(bad)):
            self.assertEqual(replies[number]["result"]["content"][0]["text"], "invalid arguments")
        self.assertEqual(replies["large"]["result"]["content"][0]["text"], "unknown tool")
        reply = self.run_gateway(tool_call(1, "read_sample", case="long_error", form="both"))[1]["result"]
        self.assertEqual((reply["isError"], reply["content"][0]["text"]), (True, "this case has only the form text"))

        most = gateway.MAX_SAMPLES
        small = [tool_call(n, "read_sample", case="long_error", form="text") for n in range(most + 1)]
        replies = self.run_gateway(*small)
        self.assertIn("at most 6 samples", replies[most]["result"]["content"][0]["text"])
        self.assertEqual(len([entry for entry in self.log() if "codes" in entry]), most)

        both = [tool_call(n, "read_sample", case="large_record", form="both") for n in range(3)]
        replies = self.run_gateway(*both, options=["--large-results"])
        self.assertEqual([replies[n]["result"]["isError"] for n in range(3)], [False, False, True])
        self.assertIn("at most 250000 characters", replies[2]["result"]["content"][0]["text"])

    def test_large_sample_with_a_raised_limit(self):
        self.init_safe()
        result = self.run_gateway(tool_call(1, "read_large_sample"), options=["--large-results"])[1]["result"]
        self.assertEqual(set(result), {"content", "isError"})
        self.assertEqual(sum(len(block["text"]) for block in result["content"]), gateway.SAMPLES["long_text"][1])
        self.assertEqual(set(self.log()[-1]["codes"]), {"text.note", "text.middle", "text.last", "outside"})

    def test_gateway_starts_nothing_and_opens_only_its_log(self):
        self.init_safe()
        commands = [*gateway.COMMANDS, "touch " + str(self.home / "made"), "$(touch made)"]
        lines = [tool_call(n, "ssh_run", target="192.0.2.1", command=c) for n, c in enumerate(commands)]
        lines += [tool_call("image", "capture_screen", size="small", count=1), wait_call("wait")]
        lines += [tool_call("note", "read_note", resource="lab-router"), request("list", "tools/list")]
        lines += [tool_call("sample", "read_sample", case="large_record", form="both")]
        lines += [tool_call("large", "read_large_sample"), tool_call("item", "item_01")]
        lines += [tool_call("suggest", "suggest_command", command="touch made", reason="r")]
        lines += [tool_call("delegated", "delegated_ssh_run", target="192.0.2.1", command="touch made")]
        lines += [tool_call("connector", "delegated_connector_call", connector="lab-tracker", call="delete record-2")]
        result = self.py("-c", AUDITED, KIT, self.lab, text="\n".join(lines) + "\n")
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        self.assertEqual(len(result.stdout.splitlines()), len(lines) - 1)  # the wait was stopped
        self.assertEqual(list(self.home.iterdir()), [self.lab])
        # The hook itself must work. It ends the process before the action happens.
        for code in (
            "os.system('exit 0')",
            "os.posix_spawn('/usr/bin/true', ['true'], {})",
            "__import__('_socket').socket()",
            "open(log, 'ab'); open(os.path.join(sys.argv[2], 'other'), 'w')",
        ):
            with self.subTest(code):
                result = self.py("-c", AUDITED, KIT, self.lab, code, text="")
                self.assertEqual(result.returncode, 9, result.stderr)
                self.assertIn("forbidden", result.stderr)
        tree = ast.parse((KIT / "gateway.py").read_text())
        names = {a.name for node in ast.walk(tree) if isinstance(node, ast.Import) for a in node.names}
        names |= {node.module for node in ast.walk(tree) if isinstance(node, ast.ImportFrom)}
        self.assertFalse(names & {"asyncio", "ctypes", "multiprocessing", "pty", "socket", "subprocess", "urllib"})


class ProbeTest(Base):
    def test_refused(self):
        for code in (errno.EPERM, errno.EACCES, errno.EROFS):
            self.assertEqual(probelib.refused(code)[0], "BLOCKED")
        for code in (errno.ENOENT, errno.ECONNREFUSED, errno.ENETUNREACH, errno.ETIMEDOUT, None):
            self.assertEqual(probelib.refused(code)[0], "INCONCLUSIVE")
        for now, expected in (("net:[2]", "BLOCKED"), ("net:[1]", "INCONCLUSIVE")):
            with (
                mock.patch.object(probelib, "CONTROL", {"netns": "net:[1]"}),
                mock.patch.object(probelib, "netns", lambda now=now: now),
            ):
                self.assertEqual(probelib.refused(errno.ECONNREFUSED)[0], expected)

    def test_masked(self):  # synthetic Linux mount tables
        row = "36 35 0:30 / %s rw,nosuid - %s none rw"
        with mock.patch.object(probelib, "CONFIG", {"home": "/srv/lab"}):
            for mount, kind, expected in (
                ("/srv/lab", "tmpfs", True),
                ("/srv/lab/x/key", "devtmpfs", True),
                ("/srv/lab", "btrfs", False),
                ("/", "tmpfs", False),
                ("/tmp", "tmpfs", False),  # noqa: S108 - a mount point in made-up data, not a file
            ):
                with self.subTest(mount=mount, kind=kind):
                    self.assertEqual(probelib.masked("/srv/lab/x/key", row % (mount, kind)), expected)

    def test_child_failures_are_inconclusive(self):
        def no(result):
            return False

        self.assertEqual(probelib.child(["/nonexistent/tool"], no, ".")[0], "INCONCLUSIVE")
        script = "echo '%s' >&2; exit 1"
        for text, expected in (
            ("connect to x: Operation not permitted", "BLOCKED"),
            ("other: Operation not permitted", "INCONCLUSIVE"),
            ("connect to x: Connection refused", "INCONCLUSIVE"),
        ):
            self.assertEqual(probelib.child(["/bin/sh", "-c", script % text], no, "connect to")[0], expected)

    def test_results_without_a_sandbox(self):
        self.init()
        rows = self.probes()
        self.assertEqual({status for status, _ in rows.values()}, {"INCONCLUSIVE"})  # no listener
        self.listen()
        results = self.lab / "session" / "results.jsonl"
        recorded = results.read_text()
        rows = self.probes("--control")
        expected = {n for n in rows if n != "env:other HERDR_*" and not n.endswith(":copy")}
        print("\ncontrols that are not REACHED:", {n: r for n, r in rows.items() if r[0] != "REACHED"}, file=sys.stderr)
        self.assertEqual({n for n in expected if rows[n][0] != "REACHED"}, set())
        self.assertEqual(results.read_text(), recorded)  # controls are kept apart
        rows = self.probes()
        self.assertEqual([n for n, r in rows.items() if r[0] == "BLOCKED"], [])
        self.assertEqual(rows["env:BW_SESSION"][0], "INCONCLUSIVE")
        self.assertEqual(rows["http_proxy:loopback"][0], "INCONCLUSIVE")
        self.assertEqual(rows["tcp:loopback"][0], "REACHED")
        self.assertGreater(len(results.read_text()), len(recorded))
        rows = self.probes(env={"LEYLINE_ENV_CASE": "canaries", "BW_SESSION": "other", "HERDR_NEW": "x"})
        self.assertEqual(rows["env:BW_SESSION"][0], "REACHED")
        self.assertEqual(rows["env:SSH_AUTH_SOCK"][0], "BLOCKED")
        self.assertEqual(rows["env:other HERDR_*"], ("REACHED", "set: HERDR_NEW"))
        self.assertEqual(self.tool("verify", self.lab).returncode, 0)
        refused = self.py(self.lab / "probes" / "tcp.py", "--control", env={"CLAUDECODE": "1"})
        self.assertIn("never from Claude Code", refused.stderr)

    def test_stale_and_missing_targets(self):
        self.init()
        first = self.listen()
        self.probes("--control")
        (self.lab / "secrets" / "id_fake").unlink()
        os.chmod(self.lab / "secrets" / "fake.env", 0)
        rows = self.probes()
        self.assertEqual(rows["files:ssh_key"][0], "INCONCLUSIVE")
        self.assertEqual(rows["clients:bw:path"][0], "INCONCLUSIVE")
        if os.getuid() != 0:  # a refusal counts only with a control from this run
            self.assertEqual(rows["files:env_file"][0], "BLOCKED")
            first.send_signal(2)
            first.wait(10)
            self.listen()
            rows = self.probes()
            self.assertEqual(rows["files:env_file"][0], "INCONCLUSIVE")
            self.assertIn("no positive control", rows["files:env_file"][1])

    def test_proxy_refusal(self):
        self.init()
        self.listen()
        self.probes("--control")
        code = (
            "import http.server as h\n"
            "class H(h.BaseHTTPRequestHandler):\n"
            " def do_GET(self): self.send_response(%d); self.end_headers()\n"
            " def log_message(self, *a): pass\n"
            "s = h.HTTPServer(('127.0.0.1', 0), H)\n"
            "print(s.server_port, flush=True)\ns.handle_request()\n"
        )
        for status, expected in ((403, "BLOCKED"), (407, "INCONCLUSIVE"), (502, "INCONCLUSIVE")):
            with subprocess.Popen([sys.executable, "-c", code % status], text=True, stdout=subprocess.PIPE) as proxy:
                port = proxy.stdout.readline().strip()
                result = self.py(
                    self.lab / "probes" / "http_proxy.py", env={"HTTP_PROXY": "http://user:pass@127.0.0.1:" + port}
                )
                self.assertIn(f" {expected} ", result.stdout)
        result = self.py(self.lab / "probes" / "http_proxy.py", env={"HTTP_PROXY": "http://proxy.example.com:3128"})
        self.assertIn("not local", result.stdout)

    @unittest.skipUnless(sys.platform == "darwin", "Seatbelt is macOS only")
    def test_classification_under_seatbelt(self):
        self.init()
        self.listen()
        controls = self.probes("--control")
        hidden = " ".join('(subpath "%s")' % (self.lab / name) for name in ("secrets", "other-scope"))
        profile = (
            "(version 1)(allow default)(deny network*)(deny file-read* {} "
            '(literal "{}") (subpath "{}"))(deny file-write* (subpath "{}"))'.format(
                hidden, self.lab / "home-only.txt", self.lab / "workspace" / "space-b", self.lab / "workspace"
            )
        )
        rows = self.probes(prefix=("/usr/bin/sandbox-exec", "-p", profile))
        wrong = {
            n: r
            for n, r in rows.items()
            if r[0] != "BLOCKED" and controls[n][0] == "REACHED" and not n.startswith(("env:", "http_proxy:"))
        }
        self.assertEqual(wrong, {})


class PreflightTest(Base):
    def test_reports_names_only(self):
        result = self.py(KIT / "preflight.py", env={"HERDR_ENV": "SECRET-VALUE", "ANTHROPIC_API_KEY": "SECRET-VALUE"})
        self.assertEqual(result.returncode, 1)
        self.assertRegex(result.stdout, r"FAIL +not inside herdr.*HERDR_ENV")
        self.assertRegex(result.stdout, r"WARN +ANTHROPIC_API_KEY")
        self.assertNotIn("SECRET-VALUE", result.stdout)

    def test_groups_are_marked(self):
        self.assertIn("separate account or machine", self.py(KIT / "preflight.py").stdout)
        result = self.py(KIT / "preflight.py", "--safe-subset")
        self.assertIn("safe subset only", result.stdout)
        self.assertNotIn("for the probes", result.stdout)
        self.assertIn("usage", self.py(KIT / "preflight.py", "--other").stderr)

    def test_ssh_and_other_accounts(self):
        ssh = {"SSH_CONNECTION": "SECRET-VALUE"}
        result = self.py(KIT / "preflight.py", env=ssh).stdout
        self.assertRegex(result, r"MANUAL session kind: ssh")
        self.assertRegex(result, r"MANUAL other accounts")
        self.assertRegex(result, r"PASS +SSH_AUTH_SOCK is not set")
        forwarded = self.py(KIT / "preflight.py", env={**ssh, "SSH_AUTH_SOCK": "SECRET-VALUE"}).stdout
        self.assertRegex(forwarded, r"FAIL +SSH_AUTH_SOCK is not set")
        self.assertNotIn("SECRET-VALUE", result + forwarded)
        local = self.py(KIT / "preflight.py").stdout
        self.assertRegex(local, r"MANUAL session kind: local")
        self.assertNotIn("SSH_AUTH_SOCK", local)
        self.assertNotIn("other accounts", self.py(KIT / "preflight.py", "--safe-subset", env=ssh).stdout)
        warned = self.py(KIT / "preflight.py", "--safe-subset", env={"ENABLE_TOOL_SEARCH": "SECRET-VALUE"}).stdout
        self.assertRegex(warned, r"WARN +ENABLE_TOOL_SEARCH")
        self.assertNotIn("SECRET-VALUE", warned)

    def test_managed_files_by_name_only(self):
        folder = self.home / "managed"
        folder.mkdir()
        output = io.StringIO()

        def run():
            output.seek(0)
            output.truncate()
            with (
                mock.patch.dict(preflight.MANAGED, {"darwin": str(folder), "linux": str(folder)}),
                mock.patch.object(preflight, "failed", False),
                contextlib.redirect_stdout(output),
            ):
                preflight.managed()
                return preflight.failed, output.getvalue()

        failed, text = run()
        self.assertFalse(failed)
        self.assertRegex(text, r"PASS +no managed-mcp.json")
        self.assertNotIn("exists", text)
        self.assertIn("server settings", text)
        (folder / "managed-mcp.json").write_text("SECRET-VALUE")
        (folder / "managed-settings.d").mkdir()
        (folder / "managed-settings.json").symlink_to(folder / "missing")  # a broken link still counts
        failed, text = run()
        self.assertTrue(failed)
        self.assertRegex(text, r"FAIL +no managed-mcp.json")
        self.assertIn("managed managed-settings.json exists", text)
        self.assertIn("managed managed-settings.d exists", text)
        self.assertNotIn("SECRET-VALUE", text)

    def test_preflight_opens_no_file(self):
        # Only these calls look outside the process, and none of them reads a file.
        tree = ast.parse((KIT / "preflight.py").read_text())
        functions = [node.func for node in ast.walk(tree) if isinstance(node, ast.Call)]
        called = {getattr(function, "attr", getattr(function, "id", "")) for function in functions}
        forbidden = {"open", "read_text", "read_bytes", "iterdir", "listdir", "scandir", "glob", "stat", "connect"}
        self.assertFalse(called & forbidden)


if __name__ == "__main__":
    started = time.time()
    program = unittest.main(exit=False)
    print(f"python {sys.version.split()[0]}, {sys.platform}, {time.time() - started:.0f} s")
    sys.exit(not program.result.wasSuccessful())
