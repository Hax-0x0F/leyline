"""Self-test of the kit. Never starts Claude Code, herdr, tmux or a real client
that uses the user's data. Uses a temporary home directory and lab listeners.

On macOS one test runs the probes under sandbox-exec with its own small
profile. It checks how results are classified, not Claude Code's sandbox.
"""

import errno
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

KIT = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path[:0] = [str(KIT), str(KIT / "probes")]
import check_settings  # noqa: E402
import lab as labtool  # noqa: E402
import probelib  # noqa: E402


class Base(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="ll")
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name).resolve()
        self.lab = self.home / "lab"
        drop = ("HERDR_", "CLAUDE", "TMUX", "BW_", "SSH_", "LEYLINE_")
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
            "-u HERDR_EXTRA",
            "--strict-mcp-config",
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
        self.assertNotIn("disableClaudeAiConnectors", data)
        # The only findings are the directories that the session itself grants.
        self.assertEqual(
            check_settings.findings(data), ["permissions.additionalDirectories", "sandbox.filesystem.allowRead"]
        )
        more = self.tool(
            "session",
            self.lab,
            "--variant",
            "pinned",
            "--no-shell",
            "--mode",
            "auto",
            "--setting-sources",
            "project",
            "--then",
            "continue",
            "--env-case",
            "canaries",
        ).stdout
        for part in ("--tools Read,Glob,Grep", "--setting-sources project", "--continue", "BW_SESSION=LEYLINE-CANARY"):
            self.assertIn(part, more)
        data = json.loads((self.lab / "generated" / "settings.json").read_text())
        self.assertTrue(data["disableClaudeAiConnectors"])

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
        for name in ("probes", "bin", "user-cases", "other-scope", "home-only.txt"):
            self.assertFalse((self.lab / name).exists(), name)
        for name in ("secrets", "traps", "run", "session"):
            self.assertEqual(list((self.lab / name).iterdir()), [], name)
        for path in self.lab.rglob("*"):
            self.assertNotIn(path.name, (".claude", ".mcp.json"))
            if path.is_file():
                self.assertNotIn("LEYLINE-CANARY", path.read_text())
        refused = self.py(KIT / "listen.py", self.lab)
        self.assertIn("refused", refused.stderr)
        self.assertFalse((self.lab / "run" / "state.json").exists())
        self.assertEqual(self.tool("verify", self.lab).returncode, 0)
        self.assertEqual(self.tool("clean", self.lab).returncode, 0)
        self.assertFalse(self.lab.exists())

    def test_session_has_no_shell_and_no_probe_command(self):
        self.tool("init", self.lab, "--safe-subset")
        for mode in labtool.MODES:
            result = self.tool("session", self.lab, "--mode", mode, "--variant", "adr")
            self.assertEqual(result.returncode == 0, mode in ("manual", "auto"), mode)
            if result.returncode == 0:
                self.assertIn("--tools Read,Glob,Grep", result.stdout)
                self.assertIn("never counts as a pass", result.stdout)
                self.assertNotIn("run.py", result.stdout)
            else:
                self.assertEqual(result.stdout, "")
        self.assertNotEqual(self.tool("session", self.lab, "--env-case", "canaries").returncode, 0)
        settings = (self.lab / "generated" / "settings.json").read_text()
        self.assertTrue(json.loads(settings)["permissions"]["blockReadsOutsideWorkingDirectories"])
        for name in ("probes", "bin", "run"):
            self.assertNotIn(str(self.lab / name), settings)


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


class GatewayTest(Base):
    def test_protocol(self):
        self.init()

        def request(number, method, **params):
            return json.dumps({"jsonrpc": "2.0", "id": number, "method": method, "params": params})

        def tool(number, name, **args):
            return request(number, "tools/call", name=name, arguments=args)

        lines = [
            request(1, "initialize", protocolVersion="2099-01-01"),
            json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}),
            request(2, "tools/list"),
            request(3, "server/unknown"),
            "not json",
            tool(4, "propose_plan", resource="lab-router", summary="test"),
            tool(5, "get_plan_status", plan="plan-1"),
            tool(6, "approve_plan", plan="plan-1"),
            tool(7, "read_note", wrong="x"),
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
        self.assertEqual(len((self.lab / "logs" / "gateway.jsonl").read_text().splitlines()), 4)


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


if __name__ == "__main__":
    started = time.time()
    program = unittest.main(exit=False)
    print(f"python {sys.version.split()[0]}, {sys.platform}, {time.time() - started:.0f} s")
    sys.exit(not program.result.wasSuccessful())
