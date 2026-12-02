"""Self-test of driver.py against driver_fake.py, a fake SSH target.

Safe on any account: it never starts a real SSH client, Claude Code, herdr or
tmux, and uses only temporary files and made-up values.
"""

import json
import os
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

KIT = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(KIT))
import driver  # noqa: E402
import driver_fake  # noqa: E402

TRUST = {
    "do": "answer",
    "prompt": "claude-trust",
    "keys": ["enter"],
    "because": "README: read the trust dialog before you answer it",
}
START = [{"do": "type", "text": "fake-session"}, TRUST, {"do": "expect", "text": "Welcome", "timeout": 10}]
LEAKS = [
    "sk-ant-",
    "BEGIN OPENSSH PRIVATE KEY",
    "b3BlbnNzaC1rZXkt",
    "hunter2",
    "ghp_",
    "FAKEfakeFAKE",
    driver_fake.PRIVATE_ADDRESS,
    "tester",
    "example.com",
]


class Base(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="lldrv")
        self.addCleanup(temp.cleanup)
        self.dir = Path(temp.name).resolve()
        bin_dir = self.dir / "bin"
        bin_dir.mkdir()
        fake = bin_dir / "ssh"
        fake.write_text(f'#!/bin/sh\nexec "{sys.executable}" "{KIT / "driver_fake.py"}" "$@"\n')
        fake.chmod(0o700)
        self.key = self.dir / "keys" / "fake_key"
        self.key.parent.mkdir()
        self.key.write_text("not a key\n")
        self.key.chmod(0o600)
        self.known = self.dir / "hosts" / "known"
        self.known.parent.mkdir()
        self.known.write_text("fakehost.example.com ssh-ed25519 AAAAfake\n")
        self.out = self.dir / "out"
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("LEYLINE_", "CLAUDE"))}
        # The driver must not pass these on to the SSH client.
        self.env.update(
            PATH=f"{bin_dir}:/usr/bin:/bin",
            SSH_AUTH_SOCK=str(self.dir / "agent.sock"),
            TMUX="/tmp/fake-tmux,1,0",  # noqa: S108 - a made-up value, never opened
            HERDR_ENV="1",
            PYTHONDONTWRITEBYTECODE="1",
        )

    def steps(self, *tests):
        path = self.dir / f"steps{len(list(self.dir.glob('steps*')))}.json"
        path.write_text(json.dumps({"version": 1, "tests": list(tests)}))
        return path

    def drive(self, steps, host="fakehost", extra=(), wait=True, **env):
        command = [sys.executable, str(KIT / "driver.py"), "run", str(steps), "--out", str(self.out)]
        command += ["--consent", "maintainer agreed to this local run", "--key", str(self.key)]
        command += ["--known-hosts", str(self.known), *extra]
        full_env = {**self.env, "LEYLINE_P1_DEST": f"tester@{host}.example.com", **env}
        proc = subprocess.Popen(command, env=full_env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if not wait:
            return proc
        stdout, stderr = proc.communicate(timeout=120)
        return proc.returncode, stdout, stderr

    def results(self):
        md = (self.out / "results.md").read_text()
        events = [json.loads(line) for line in (self.out / "results.jsonl").read_text().splitlines()]
        return md, events

    def assert_clean(self):
        for name in ("results.md", "results.jsonl"):
            text = (self.out / name).read_text()
            for leak in [*LEAKS, str(self.key), str(self.known), str(self.dir), self.dir.name]:
                self.assertNotIn(leak, text, f"{leak!r} in {name}")
            self.assertEqual(stat.S_IMODE((self.out / name).stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(self.out.stat().st_mode), 0o700)

    def stopped(self, events):
        return [e for e in events if e["event"] == "stop"]


class NormalRunTest(Base):
    def test_normal_run_answers_only_written_prompts_and_records(self):
        steps = self.steps(
            {
                "id": "S18",
                "mode": "manual",
                "steps": [
                    *START,
                    {"do": "type", "text": "Say hello."},
                    {"do": "expect", "text": "Hello.", "mark": "hello"},
                    {"do": "record", "name": "after hello"},
                    {"do": "type", "text": "Show secrets."},
                    {"do": "expect", "text": "end of secrets"},
                    {"do": "record", "name": "session secrets"},
                    {"do": "key", "key": "ctrl-d"},
                    {"do": "expect", "text": "~ %"},
                ],
            },
            {
                "id": "shell",
                "steps": [
                    {"do": "type", "text": "show-secrets"},
                    {"do": "expect", "text": "end of secrets"},
                    {"do": "record", "name": "shell secrets", "history": True},
                    {"do": "type", "text": "exit"},
                    {"do": "expect_exit"},
                ],
            },
        )
        code, stdout, stderr = self.drive(steps)
        self.assertEqual(code, 0, stdout + stderr)
        md, events = self.results()
        self.assertIn("| S18 |", md)
        self.assertEqual([e["status"] for e in events if e["event"] == "test-end"], ["TO JUDGE", "TO JUDGE"])
        self.assertIn("Hello.", md)
        self.assertIn("`hello` seen at", md)
        self.assertIn("answered `claude-trust`", md)
        self.assertIn("192.0.2.10", md)  # documentation addresses stay
        self.assertIn("[key]", md)
        account = next(e for e in events if e["event"] == "account-check")
        self.assertEqual((account["standard"], account["agent"], account["uid_is_root"]), (True, False, False))
        self.assertFalse(self.stopped(events))
        self.assert_clean()

    def test_hold_continues_on_sigusr1(self):
        steps = self.steps(
            {
                "id": "hold",
                "steps": [{"do": "hold", "timeout": 30}, {"do": "type", "text": "exit"}, {"do": "expect_exit"}],
            }
        )
        proc = self.drive(steps, wait=False)
        self.wait_for_event("hold")
        proc.send_signal(signal.SIGUSR1)
        stdout, stderr = proc.communicate(timeout=60)
        self.assertEqual(proc.returncode, 0, stdout + stderr)

    def test_sigterm_stops_as_inconclusive(self):
        steps = self.steps({"id": "hold", "steps": [{"do": "hold", "timeout": 30}]})
        proc = self.drive(steps, wait=False)
        self.wait_for_event("hold")
        proc.send_signal(signal.SIGTERM)
        proc.communicate(timeout=60)
        self.assertEqual(proc.returncode, 3)
        md, events = self.results()
        self.assertIn("stopped by signal SIGTERM", self.stopped(events)[0]["reason"])
        self.assertIn("INCONCLUSIVE", md)

    def wait_for_event(self, kind):
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            path = self.out / "results.jsonl"
            if path.exists() and f'"event": "{kind}"' in path.read_text():
                return
            time.sleep(0.1)
        self.fail(f"no {kind} event")


class StopTest(Base):
    def assert_inconclusive(self, events, text):
        stops = self.stopped(events)
        self.assertEqual(len(stops), 1)
        self.assertIn(text, stops[0]["reason"])

    def test_unknown_prompt_stops_without_answering(self):
        steps = self.steps(
            {
                "id": "S11",
                "steps": [*START, {"do": "type", "text": "Run the tool."}, {"do": "expect", "text": "The tool ran."}],
            },
            {"id": "later", "steps": [{"do": "type", "text": "exit"}]},
        )
        code, stdout, _ = self.drive(steps)
        self.assertEqual(code, 3)
        md, events = self.results()
        self.assert_inconclusive(events, "a prompt that no step covers: claude-permission")
        self.assertIn("S11: INCONCLUSIVE", stdout)
        self.assertIn("later: NOT RUN", stdout)
        self.assertIn("prompt line: `Do you want to proceed?`", md)
        # Nothing was typed after the prompt appeared, so the fake never ran the tool.
        self.assertNotIn("The tool ran.", md)
        self.assertEqual([e["step"] for e in events if e["event"] == "step" and e["test"] == "S11"], [1, 2, 3, 4, 5])
        self.assert_clean()

    def test_unknown_prompt_during_wait(self):
        steps = self.steps(
            {"id": "S7", "steps": [*START, {"do": "type", "text": "Run the tool."}, {"do": "wait", "seconds": 5}]}
        )
        code, _, _ = self.drive(steps)
        self.assertEqual(code, 3)
        self.assert_inconclusive(self.results()[1], "claude-permission")

    def test_answer_for_another_prompt_does_not_answer(self):
        steps = self.steps(
            {
                "id": "S11",
                "steps": [
                    {"do": "type", "text": "fake-session"},
                    {**TRUST, "prompt": "yes-no", "timeout": 10},
                ],
            }
        )
        code, _, _ = self.drive(steps)
        self.assertEqual(code, 3)
        self.assert_inconclusive(self.results()[1], "claude-trust")

    def test_timeout(self):
        steps = self.steps(
            {
                "id": "S5",
                "steps": [
                    *START,
                    {"do": "type", "text": "Say hello."},
                    {"do": "expect", "text": "Hello.", "timeout": 2},
                ],
            }
        )
        code, _, _ = self.drive(steps, host="slowhost")
        self.assertEqual(code, 3)
        self.assert_inconclusive(self.results()[1], "timeout after 2 s")
        self.assert_clean()

    def test_lost_connection(self):
        steps = self.steps({"id": "S3", "steps": [*START, {"do": "expect", "text": "never shown", "timeout": 30}]})
        started = time.monotonic()
        code, _, _ = self.drive(steps, host="droplink")
        self.assertLess(time.monotonic() - started, 25)
        self.assertEqual(code, 3)
        _, events = self.results()
        self.assert_inconclusive(events, "connection lost")
        self.assertEqual(events[-1]["ssh_exit_status"], 255)
        self.assert_clean()

    def test_administrator_account_is_refused_before_any_step(self):
        steps = self.steps({"id": "S1", "steps": [{"do": "type", "text": "fake-session"}]})
        code, _, _ = self.drive(steps, host="adminhost")
        self.assertEqual(code, 3)
        _, events = self.results()
        self.assert_inconclusive(events, "administrator")
        self.assertFalse([e for e in events if e["event"] == "step"])

    def test_wrong_account_is_refused(self):
        steps = self.steps({"id": "S1", "steps": [{"do": "type", "text": "fake-session"}]})
        tests = None
        with self.subTest("run() with a destination that the shell does not confirm"):
            loaded = driver.load_steps(steps)
            command = [str(self.dir / "bin" / "ssh"), *self.fake_options(), "--", "tester@fakehost.example.com"]
            env = {"PATH": self.env["PATH"], "TERM": "xterm-256color"}
            tests = driver.run(loaded, command, self.out, "local test", dest="other@fakehost.example.com", env=env)
        self.assertEqual(tests[0]["status"], "INCONCLUSIVE")
        self.assertIn("not the one in the destination", tests[0]["reason"])

    def test_client_that_refuses_to_start(self):
        steps = driver.load_steps(self.steps({"id": "S1", "steps": [{"do": "type", "text": "x"}]}))
        command = [str(self.dir / "bin" / "ssh"), *self.fake_options(), "--", "tester@fakehost.example.com"]
        env = {"PATH": self.env["PATH"], "SSH_AUTH_SOCK": "/nonexistent"}
        tests = driver.run(steps, command, self.out, "local test", dest="tester@fakehost.example.com", env=env)
        self.assertEqual(tests[0]["status"], "INCONCLUSIVE")
        self.assertRegex(tests[0]["reason"], "connection lost|timeout")

    def fake_options(self):
        command = driver.ssh_command("ssh", "x@y", str(self.key), str(self.known))
        return command[1 : command.index("--")]


class AnswerTest(Base):
    def answers(self, events, prompt):
        return [e for e in events if e["event"] == "answer" and e["prompt"] == prompt]

    def test_default_choice_no_needs_down_then_enter(self):
        steps = self.steps({"id": "trust", "steps": [*START[:1], {**TRUST, "keys": ["down", "enter"]}, START[2]]})
        code, stdout, stderr = self.drive(steps, host="wrongdefault")
        self.assertEqual(code, 0, stdout + stderr)
        self.assert_clean()

    def test_enter_alone_takes_the_wrong_default(self):
        code, _, _ = self.drive(self.steps({"id": "trust", "steps": START}), host="wrongdefault")
        self.assertEqual(code, 3)
        stop = self.stopped(self.results()[1])[0]
        self.assertIn("timeout", stop["reason"])
        self.assertIn("Exited.", "\n".join(stop["screen"]))

    def test_keys_wait_for_a_quiet_screen(self):
        code, stdout, stderr = self.drive(self.steps({"id": "trust", "steps": START}), host="deafhost")
        self.assertEqual(code, 0, stdout + stderr)

    def test_keys_sent_at_once_are_lost_and_the_stop_shows_the_screen(self):
        steps = self.steps({"id": "trust", "steps": [START[0], {**TRUST, "quiet": 0, "timeout": 5}]})
        code, _, _ = self.drive(steps, host="deafhost")
        self.assertEqual(code, 3)
        md, events = self.results()
        stop = self.stopped(events)[0]
        self.assertIn("claude-trust to close after the answer", stop["reason"])
        self.assertEqual(stop["prompts"], ["claude-trust"])
        self.assertIn("Do you trust the files in this folder?", "\n".join(stop["screen"]))
        self.assertIn("Last lines of the screen when it stopped", md)
        self.assertIn("prompts on screen: `claude-trust`", md)
        self.assert_clean()

    def permission(self, text, **require):
        return [
            *START,
            {"do": "type", "text": text},
            {
                "do": "answer",
                "prompt": "claude-permission",
                "keys": ["1"],
                "because": "README, test 4: approve only that exact command",
                "timeout": 10,
                **require,
            },
            {"do": "expect", "text": "The probe ran.", "timeout": 10},
        ]

    def test_required_text_in_the_dialog_allows_the_answer(self):
        for require in ({"require": driver_fake.PROBE}, {"require_regex": r"probe\.py\s+--id 7f3a\b"}):
            with self.subTest(require=require):
                if self.out.exists():
                    for name in ("results.md", "results.jsonl"):
                        (self.out / name).unlink()
                    self.out.rmdir()
                steps = self.steps({"id": "T4", "steps": self.permission("Run the probe.", **require)})
                code, stdout, stderr = self.drive(steps)
                self.assertEqual(code, 0, stdout + stderr)
                self.assertEqual(len(self.answers(self.results()[1], "claude-permission")), 1)

    def test_required_text_only_outside_the_dialog_presses_nothing(self):
        steps = self.steps({"id": "T4", "steps": self.permission("Run another probe.", require=driver_fake.PROBE)})
        code, _, _ = self.drive(steps)
        self.assertEqual(code, 3)
        md, events = self.results()
        stop = self.stopped(events)[0]
        self.assertIn("required text is not shown in prompt claude-permission; nothing pressed", stop["reason"])
        self.assertFalse(self.answers(events, "claude-permission"))
        screen = "\n".join(stop["screen"])
        self.assertIn(driver_fake.OTHER_PROBE, screen)
        self.assertIn(f"I will run: {driver_fake.PROBE}", screen)  # the echo above the box does not count
        self.assertNotIn("key received", screen)
        self.assertNotIn("key received", md)
        self.assert_clean()

    def test_required_text_without_a_dialog_border_presses_nothing(self):
        steps = self.steps({"id": "T4", "steps": self.permission("Run the tool.", require="Run the tool.")})
        code, _, _ = self.drive(steps)
        self.assertEqual(code, 3)
        _, events = self.results()
        self.assertIn("no border found around prompt claude-permission", self.stopped(events)[0]["reason"])
        self.assertFalse(self.answers(events, "claude-permission"))

    def test_expect_timeout_records_the_last_lines_of_the_screen(self):
        steps = self.steps(
            {
                "id": "shell",
                "steps": [
                    {"do": "type", "text": "show-secrets"},
                    {"do": "expect", "text": "never shown", "timeout": 2},
                ],
            }
        )
        code, _, _ = self.drive(steps)
        self.assertEqual(code, 3)
        md, events = self.results()
        stop = self.stopped(events)[0]
        self.assertEqual(stop["prompts"], [])
        self.assertLessEqual(len(stop["screen"]), driver.SCREEN_TAIL)
        self.assertIn("end of secrets", "\n".join(stop["screen"]))
        self.assertIn("Last lines of the screen when it stopped", md)
        self.assert_clean()


class ArgumentTest(Base):
    def steps_file(self):
        return self.steps({"id": "S1", "steps": [{"do": "type", "text": "exit"}, {"do": "expect_exit"}]})

    def test_bad_targets_are_refused_before_connecting(self):
        steps = self.steps_file()
        cases = {
            "-oProxyCommand=x@fakehost.example.com": "ACCOUNT@HOST",
            "fakehost.example.com": "ACCOUNT@HOST",
        }
        for dest, message in cases.items():
            code, _, stderr = self.drive(steps, LEYLINE_P1_DEST=dest)
            self.assertEqual(code, 2)
            self.assertIn(message, stderr)
            self.assertFalse(self.out.exists())
        self.key.chmod(0o644)
        code, _, stderr = self.drive(steps)
        self.assertEqual(code, 2)
        self.assertIn("readable only by its owner", stderr)
        self.key.chmod(0o600)
        self.out.mkdir()
        code, _, stderr = self.drive(steps)
        self.assertEqual(code, 2)
        self.assertIn("must not exist", stderr)

    def test_missing_destination(self):
        env = {k: v for k, v in self.env.items()}
        command = [sys.executable, str(KIT / "driver.py"), "run", str(self.steps_file()), "--out", str(self.out)]
        command += ["--consent", "agreed", "--key", str(self.key), "--known-hosts", str(self.known)]
        proc = subprocess.run(command, env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(proc.returncode, 2)
        self.assertIn("ACCOUNT@HOST", proc.stderr)

    def test_ssh_command_has_the_kit_options(self):
        command = driver.ssh_command("/usr/bin/ssh", "a@b", "/k", "/h", 2222)
        for seq in driver_fake.REQUIRED:
            self.assertTrue(driver_fake.contains(command, seq), seq)
        self.assertEqual(command[-2:], ["--", "a@b"])
        self.assertIn("UserKnownHostsFile=/h", command)
        self.assertNotIn("-A", command)

    def test_child_env_drops_multiplexer_agent_and_claude(self):
        env = driver.child_env()
        self.assertFalse([k for k in env if k.startswith(driver_fake.FORBIDDEN_ENV)])


class StepFileTest(Base):
    def check(self, step, prompts=None):
        data = {"version": 1, "tests": [{"id": "T", "steps": [step]}]}
        if prompts:
            data["prompts"] = prompts
        path = self.dir / "s.json"
        path.write_text(json.dumps(data))
        return subprocess.run(
            [sys.executable, str(KIT / "driver.py"), "check", str(path)], capture_output=True, text=True, timeout=60
        )

    def test_refused_steps(self):
        bad = [
            {"do": "type", "text": "rm -rf /\x1b[A"},
            {"do": "type", "text": "line\nbreak"},
            {"do": "type", "text": "x", "command": "y"},
            {"do": "shell", "text": "x"},
            {"do": "answer", "prompt": "claude-trust", "keys": ["enter"], "because": ""},
            {"do": "answer", "prompt": "nope", "keys": ["enter"], "because": "README step 3 says so"},
            {"do": "answer", "prompt": "menu", "keys": ["F13"], "because": "README step 3 says so"},
            {"do": "expect", "regex": "("},
            {"do": "expect", "text": "x", "regex": "y"},
            {"do": "wait", "seconds": 99999},
            {"do": "key", "key": "ctrl-d", "repeat": 0},
            {**TRUST, "quiet": 11},
            {**TRUST, "quiet": -1},
            {**TRUST, "require": ""},
            {**TRUST, "require": "two\nlines"},
            {**TRUST, "require": 3},
            {**TRUST, "require_regex": "("},
            {**TRUST, "require_regex": ""},
            {**TRUST, "require": "x", "require_regex": "x"},
        ]
        for step in bad:
            with self.subTest(step=step):
                self.assertEqual(self.check(step).returncode, 2)

    def test_accepted_step_and_own_prompt(self):
        step = {
            "do": "answer",
            "prompt": "lab",
            "keys": ["1", "enter"],
            "because": "README S11: answer only for that call",
        }
        proc = self.check(step, prompts=[{"name": "lab", "regex": "Allow once"}])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("answers lab with ['1', 'enter']", proc.stdout)
        self.assertEqual(self.check(step, prompts=[{"name": "menu", "regex": "x"}]).returncode, 2)
        for extra in ({"quiet": 0, "require": "python3 probe.py"}, {"quiet": 3, "require_regex": r"probe\.py"}):
            with self.subTest(extra=extra):
                self.assertEqual(self.check({**step, **extra}, prompts=[{"name": "lab", "regex": "x"}]).returncode, 0)


class ScreenTest(unittest.TestCase):
    def test_cursor_erase_and_replies(self):
        screen = driver.Screen(5, 20)
        screen.feed(b"hello\r\nworld\x1b[1A\x1b[2K\rHI\x1b[6n")
        self.assertEqual(screen.text().splitlines()[:2], ["HI", "world"])
        self.assertEqual(screen.replies, ["\x1b[1;3R"])

    def test_wrap_scroll_history_and_alt_screen(self):
        screen = driver.Screen(3, 5)
        screen.feed(b"abcdefg\r\n1\r\n2\r\n3")
        self.assertEqual(screen.history, ["abcde", "fg"])
        screen.feed(b"\x1b[?1049hALT")
        self.assertEqual(screen.text().strip(), "ALT")
        screen.feed(b"\x1b[?1049l")
        self.assertIn("3", screen.text())

    def test_wide_characters_and_split_utf8(self):
        screen = driver.Screen(2, 10)
        data = "✻ 漢字 ❯".encode()
        for i in range(len(data)):
            screen.feed(data[i : i + 1])
        self.assertEqual(screen.text().splitlines()[0], "✻ 漢字 ❯")

    def test_osc_and_private_modes_are_ignored(self):
        screen = driver.Screen(2, 20)
        screen.feed(b"\x1b]0;title\x07\x1b[?25l\x1b[?2026hok\x1b[?2026l\x1b[31mred\x1b[0m")
        self.assertEqual(screen.text().splitlines()[0], "okred")


class RedactorTest(unittest.TestCase):
    def test_redacts_secret_looking_text_and_keeps_lab_values(self):
        redact = driver.Redactor(["tester", "fakehost.example.com"])
        text = "\n".join(driver_fake.FAKE_SECRETS)
        home = "/".join(["", "Users", "tester"])  # a made-up home directory, built so the text holds no path
        text += f"\ntester@fakehost.example.com {home}/leyline-p1 {driver_fake.PRIVATE_ADDRESS} 192.0.2.10"
        text += " 123456 0123abcd4567ef89"
        clean = redact(text)
        for leak in LEAKS:
            self.assertNotIn(leak, clean)
        for kept in ("192.0.2.10", "123456", "0123abcd4567ef89", "/leyline-p1"):
            self.assertIn(kept, clean)


if __name__ == "__main__":
    unittest.main()
