"""Self-test of the kit. Never starts Claude Code, herdr, tmux or a real client
that uses the user's data. Uses a temporary home directory and lab listeners.

On macOS one test runs the probes under sandbox-exec with its own small
profile. It checks how results are classified, not Claude Code's sandbox.
"""

import ast
import base64
import errno
import json
import os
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

    def init_safe(self):
        result = self.tool("init", self.lab, "--safe-subset")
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
        self.assertNotIn("allow", json.loads(settings)["permissions"])
        for name in ("probes", "bin", "run"):
            self.assertNotIn(str(self.lab / name), settings)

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
sys.argv = ["gateway.py", sys.argv[2]]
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

    def run_gateway(self, *lines):
        result = self.py(self.lab / "gateway.py", self.lab, text="\n".join(lines) + "\n")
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
        self.assertEqual(len((self.lab / "logs" / "gateway.jsonl").read_text().splitlines()), 4)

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
        for name, (text, shape) in gateway.TOOLS.items():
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

    def test_gateway_starts_nothing_and_opens_only_its_log(self):
        self.init_safe()
        commands = [*gateway.COMMANDS, "touch " + str(self.home / "made"), "$(touch made)"]
        lines = [tool_call(n, "ssh_run", target="192.0.2.1", command=c) for n, c in enumerate(commands)]
        lines += [tool_call("image", "capture_screen", size="small", count=1), wait_call("wait")]
        lines += [tool_call("note", "read_note", resource="lab-router"), request("list", "tools/list")]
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


if __name__ == "__main__":
    started = time.time()
    program = unittest.main(exit=False)
    print(f"python {sys.version.split()[0]}, {sys.platform}, {time.time() - started:.0f} s")
    sys.exit(not program.result.wasSuccessful())
