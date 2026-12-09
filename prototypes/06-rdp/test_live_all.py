"""Offline tests of live_all.py: no lab, no network. run.sh runs them.

They cover the parts of the unattended run that the second live run on
2026-12-08 showed wrong: the HTML check, verdicts that passed without
data, an SSH call that hung without saying which, and event lines that
were not kept.
"""

import base64
import datetime
import importlib.util
import os
import stat
import sys
import tempfile
import time
import types
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("live_all", os.path.join(HERE, "live_all.py"))
live_all = importlib.util.module_from_spec(spec)
spec.loader.exec_module(live_all)


def cf_html_bytes(fragment_bytes):
    """CF_HTML around a fragment, as the server's script builds it."""
    pre, post = b"<html><body>\r\n<!--StartFragment-->", b"<!--EndFragment-->\r\n</body></html>"
    fmt = "Version:0.9\r\nStartHTML:{:010d}\r\nEndHTML:{:010d}\r\nStartFragment:{:010d}\r\nEndFragment:{:010d}\r\n"
    h = len(fmt.format(0, 0, 0, 0))
    sf = h + len(pre)
    ef = sf + len(fragment_bytes)
    eh = ef + len(post)
    return fmt.format(h, eh, sf, ef).encode() + pre + fragment_bytes + post + b"\0"


def executable(folder, name, text):
    path = os.path.join(folder, name)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)
    return path


class HtmlCheck(unittest.TestCase):
    def test_utf8_cf_html_gives_the_fragment(self):
        raw = cf_html_bytes(live_all.HTML.encode("utf-8"))
        frag, utf8, size = live_all.cf_html(base64.b64encode(raw).decode())
        self.assertEqual(frag, live_all.HTML)
        self.assertTrue(utf8)
        self.assertEqual(size, len(raw) - 1)

    def test_ansi_cf_html_is_not_taken_for_the_fragment(self):
        # What PowerShell 5.1's Set-Clipboard -AsHtml put on the server's
        # clipboard: best-fit Latin letters and one ANSI byte (0xF3).
        ansi = b"<b>Zaz\xf3lc</b> <i>gesla</i> jazn"
        frag, utf8, _ = live_all.cf_html(base64.b64encode(cf_html_bytes(ansi)).decode())
        self.assertFalse(utf8)
        self.assertNotEqual(frag, live_all.HTML)

    def test_a_result_row_holds_ascii_only(self):
        self.assertEqual(live_all.table_text("typed: 'A\u0105' | x"), "typed: 'A\\u0105' \\| x")

    def test_a_result_row_is_one_markdown_cell(self):
        detail = "['FreeRDP: [DEBUG][com.freerdp.codec] - decoder: `hardware`'] a\n\"<b>\" |"
        self.assertEqual(
            live_all.table_text(detail),
            "\\['FreeRDP: \\[DEBUG\\]\\[com.freerdp.codec\\] - decoder: \\`hardware\\`'\\] a \"\\<b\\>\" \\|",
        )

    def test_nothing_on_the_clipboard(self):
        self.assertEqual(live_all.cf_html(None), ("", True, 0))


class Verdicts(unittest.TestCase):
    def test_no_devices_needs_both_lists(self):
        self.assertFalse(live_all.no_devices_verdict({}))
        self.assertFalse(live_all.no_devices_verdict({"error": "x", "before_exists": False}))
        self.assertFalse(live_all.no_devices_verdict({"devices": [], "devices_error": "denied"}))
        self.assertFalse(live_all.no_devices_verdict({"devices": ["Printer: x"], "printers": []}))
        self.assertTrue(live_all.no_devices_verdict({"devices": [], "printers": []}))

    def test_rdpdr_summary_counts_the_drive_and_user_logged_on(self):
        lines = [
            "[INFO][com.freerdp.channels.rdpdr.client] - registered [ drive] device #1: Leyline (type= 8 id= 1)",
            "[DEBUG][com.freerdp.channels.rdpdr.client] - [RDPDR] transition from RDPDR_CHANNEL_STATE_READY "
            "to RDPDR_CHANNEL_STATE_USER_LOGGEDON",
        ]
        self.assertIn("drives registered with the server: 1", live_all.rdpdr_summary(lines))
        self.assertIn("USER_LOGGEDON: 1", live_all.rdpdr_summary(lines))
        self.assertEqual(live_all.rdpdr_summary([]), "no rdpdr lines in FreeRDP's log")

    def test_removed_drive_needs_a_request_to_pass(self):
        self.assertIsNone(live_all.removed_drive_verdict(True, True, []))
        self.assertTrue(live_all.removed_drive_verdict(True, True, [3]))
        self.assertFalse(live_all.removed_drive_verdict(False, True, [3]))
        self.assertFalse(live_all.removed_drive_verdict(True, False, []))


class LiveSection(unittest.TestCase):
    OLD = """# Results

text

## Live checks

Written by `run.sh live-all` on 2026-12-09, from macOS 27.2.1, against the lab
server with its test account.

1 INFO, 3 PASS.

| Id | Area | Check | Result | What happened |
|---|---|---|---|---|
| V0 | mac | Where | INFO | old mac |
| V3 | clipboard | Text | PASS | old text |
| L-none-default | link | None | PASS | old link |
| V27 | files | Nothing left | PASS | old left |
"""

    def write(self, rows, only):
        path = os.path.join(tempfile.mkdtemp(prefix="leyline-p6-test."), "results.md")
        with open(path, "w", encoding="utf-8") as f:
            f.write(self.OLD)
        res = live_all.Results([])
        for r in rows:
            res.rows.append(r)
        cfg = types.SimpleNamespace(only=only, outage="shutdown")
        live_all.write_results(path, res, cfg, datetime.datetime(2026, 12, 9, 3, 20))
        with open(path, encoding="utf-8") as f:
            return f.read()

    def test_a_partial_run_replaces_only_its_areas(self):
        text = self.write(
            [
                ("V0", "mac", "Where", "INFO", "new mac"),
                ("L-bad-minimum", "link", "Bad", "FAIL", "new bad"),
                ("V27", "files", "Nothing left", "PASS", "new left"),
            ],
            "profiles",
        )
        rows = [x for x in text.splitlines() if x.startswith("| ") and not x.startswith("| Id")]
        self.assertEqual(
            rows,
            [
                "| V0 | mac | Where | INFO | new mac |",
                "| V3 | clipboard | Text | PASS | old text |",
                "| L-bad-minimum | link | Bad | FAIL | new bad |",
                "| V27 | files | Nothing left | PASS | new left |",
            ],
        )
        self.assertIn("- 2026-12-09: every area", text)
        self.assertIn("- 2026-12-09 03:20: areas link (`--only profiles`), drop: shutdown", text)
        self.assertIn("1 FAIL, 1 INFO, 2 PASS.", text)
        self.assertTrue(text.startswith("# Results\n\ntext\n\n## Live checks"))

    def test_a_full_run_replaces_everything(self):
        text = self.write([("V3", "clipboard", "Text", "FAIL", "new")], "")
        rows = [x for x in text.splitlines() if x.startswith("| ") and not x.startswith("| Id")]
        self.assertEqual(rows, ["| V3 | clipboard | Text | FAIL | new |"])
        self.assertIn("- 2026-12-09 03:20: every area, drop: shutdown", text)
        self.assertNotIn("- 2026-12-09: every area\n", text)


class Profiles(unittest.TestCase):
    def test_a_later_band_means_the_window_passed(self):
        self.assertTrue(live_all.passed("poor", "bad"))
        self.assertTrue(live_all.passed("none", "minimum"))
        self.assertFalse(live_all.passed("bad", "poor"))
        self.assertFalse(live_all.passed("poor", "poor"))
        self.assertFalse(live_all.passed("poor", "between"))
        self.assertFalse(live_all.passed("poor", "outage"))

    def test_the_netem_command_names_both_addresses(self):
        self.assertEqual(
            live_all.netem_command("bad", "192.0.2.10", "192.0.2.20"),
            "sudo ./netem.sh apply bad --client 192.0.2.10 --vm 192.0.2.20",
        )
        self.assertEqual(
            live_all.netem_command("outage", "192.0.2.10", "192.0.2.20"),
            "sudo ./netem.sh outage --client 192.0.2.10 --vm 192.0.2.20",
        )
        self.assertEqual(live_all.vm_address("192.0.2.20"), "192.0.2.20")

    def test_the_outage_waits_for_the_gap_after_minimum(self):
        run = live_all.Run(types.SimpleNamespace(profiles="schedule", gateway="g", gateway_port=443), None, None, None)
        seen = iter([900.0, 900.0, 10.0])  # Minimum twice, then the gap (none)
        old_rtt, old_sleep = live_all.rtt, live_all.time.sleep
        live_all.rtt = lambda host, port: next(seen)
        live_all.time.sleep = lambda s: None
        try:
            self.assertTrue(run.wait_band("none", 60))
        finally:
            live_all.rtt, live_all.time.sleep = old_rtt, old_sleep

    def test_the_run_stops_waiting_for_a_profile_that_went_by(self):
        run = live_all.Run(types.SimpleNamespace(profiles="schedule", gateway="g", gateway_port=443), None, None, None)
        old_rtt, old_sleep = live_all.rtt, live_all.time.sleep
        live_all.rtt = lambda host, port: 450.0  # Bad's band (330 to 700 ms)
        live_all.time.sleep = lambda s: None
        try:
            t0 = time.monotonic()
            self.assertFalse(run.wait_profile("poor"))
            self.assertLess(time.monotonic() - t0, 1)
            self.assertTrue(run.wait_profile("bad"))
        finally:
            live_all.rtt, live_all.time.sleep = old_rtt, old_sleep


class ProfilesOnly(unittest.TestCase):
    def test_only_the_named_profiles_run(self):
        cfg = types.SimpleNamespace(gateway="g", profiles_only="bad,minimum", profiles="schedule")
        run = live_all.Run(cfg, None, None, live_all.Results([]))
        seen = []
        run.shared_log = lambda: ""
        run.wait_profile = lambda name: seen.append(("wait", name)) or True
        run.measure = lambda profile, which, hold: seen.append((profile, which, hold)) or (None, {})
        run.outage_profile = lambda: seen.append(("outage",))
        run.profiles()
        self.assertEqual(
            seen,
            [
                ("wait", "bad"),
                ("bad", "minimum", 0),
                ("bad", "default", 0),
                ("wait", "minimum"),
                ("minimum", "minimum", 900),
                ("minimum", "default", 0),
            ],
        )


class Ssh(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="leyline-p6-test.")
        self.path = os.environ["PATH"]
        os.environ["PATH"] = self.dir + os.pathsep + self.path
        self.log_path = os.path.join(self.dir, "ssh.log")
        self.log = open(self.log_path, "w", encoding="utf-8")  # noqa: SIM115

    def tearDown(self):
        os.environ["PATH"] = self.path
        self.log.close()

    def test_a_call_that_hangs_names_itself(self):
        executable(self.dir, "ssh", "#!/bin/sh\nexec sleep 30\n")
        w = live_all.Windows("lab", self.log, "gateway")
        with self.assertRaises(RuntimeError) as e:
            w.ps("$x = 1\n'done'", timeout=1, what="read the gateway's log")
        self.assertIn("read the gateway's log", str(e.exception))
        self.assertIn("gateway", str(e.exception))
        self.log.flush()
        with open(self.log_path, encoding="utf-8") as f:
            text = f.read()
        self.assertIn("TIMEOUT after 1 s", text)
        self.assertNotIn("lab", text.replace("'read the gateway", ""))

    def test_a_call_is_logged_with_its_time(self):
        executable(self.dir, "ssh", "#!/bin/sh\ncat >/dev/null\necho done\n")
        w = live_all.Windows("lab", self.log)
        self.assertEqual(w.ps("'done'"), "done")
        self.log.flush()
        with open(self.log_path, encoding="utf-8") as f:
            self.assertRegex(f.read(), r"--- ssh user \d\d:\d\d:\d\d \"'done'\" rc=0 \d+\.\d s")

    def test_a_read_that_hangs_once_is_tried_again(self):
        # The first call hangs, as the first SSH logon after a sign-out did.
        count = os.path.join(self.dir, "count")
        executable(
            self.dir,
            "ssh",
            f'#!/bin/sh\necho x >> "{count}"\n'
            f'if [ "$(wc -l < "{count}")" -eq 1 ]; then exec sleep 30; fi\n'
            "cat >/dev/null\necho 2026-12-08T16:09:41Z\n",
        )
        w = live_all.Windows("lab", self.log)
        self.assertEqual(w.ps("'x'", 1, retries=2), "2026-12-08T16:09:41Z")
        self.log.flush()
        with open(self.log_path, encoding="utf-8") as f:
            text = f.read()
        self.assertIn("TIMEOUT after 1 s", text)
        self.assertIn("trying again (1 of 2)", text)

    def test_a_sign_out_is_followed_by_a_short_logon_that_may_hang(self):
        # Call 1 signs the session out, call 2 (quser) lists no session,
        # call 3 (the first logon after it) hangs, call 4 succeeds; then the
        # real call (5) runs.
        count = os.path.join(self.dir, "count")
        executable(
            self.dir,
            "ssh",
            f'#!/bin/sh\necho x >> "{count}"\nn="$(wc -l < "{count}")"\n'
            'if [ "$n" -eq 3 ]; then exec sleep 30; fi\n'
            'cat >/dev/null\nif [ "$n" -eq 1 ]; then echo "logged off 5"; else echo ready; fi\n',
        )
        w = live_all.Windows("lab", self.log)
        w.settle_timeout = 1
        w.quiet = 0
        self.assertEqual(w.logoff_rdp(), "logged off 5")
        self.assertEqual(w.ps("'ready'", 5), "ready")
        with open(count, encoding="utf-8") as f:
            self.assertEqual(len(f.readlines()), 5)

    def test_a_task_start_that_hangs_is_tried_again_with_the_same_nonce(self):
        # Each call's script is kept; the first call hangs.
        count = os.path.join(self.dir, "count")
        executable(
            self.dir,
            "ssh",
            f'#!/bin/sh\necho x >> "{count}"\nn=$(($(wc -l < "{count}")))\n'
            f'cat > "{self.dir}/script-$n"\n'
            'if [ "$n" -eq 1 ]; then exec sleep 30; fi\necho started\n',
        )
        w = live_all.Windows("lab", self.log)
        real = w.ps
        w.ps = lambda script, timeout=120, what=None, retries=0: real(script, 1, what, retries)
        self.assertEqual(w.start_task("type", "$r.x = 1"), "started")
        scripts = []
        for n in (1, 2):
            with open(os.path.join(self.dir, f"script-{n}"), encoding="ascii") as f:
                scripts.append(f.read())
        self.assertEqual(scripts[0], scripts[1])
        self.assertIn("$def.RegistrationInfo.Description = $nonce", scripts[0])
        self.assertNotIn("@NONCE@", scripts[0])

    def test_reads_for_the_test_user_go_through_the_administrator(self):
        targets = os.path.join(self.dir, "targets")
        executable(
            self.dir,
            "ssh",
            f'#!/bin/sh\nfor a; do case "$a" in *-target) echo "$a" >> "{targets}";; esac; done\n'
            "cat >/dev/null\necho 2026-12-08T17:07:09Z\n",
        )
        w = live_all.Windows("user-target", self.log)
        w.account = "tester"
        self.assertEqual(w.now(), "2026-12-08T17:07:09Z")
        w.admin = live_all.Windows("admin-target", self.log, "gateway")
        self.assertEqual(w.now(), "2026-12-08T17:07:09Z")
        with open(targets, encoding="utf-8") as f:
            self.assertEqual(f.read().split(), ["user-target", "admin-target"])

    def test_the_run_waits_for_the_logon_event_as_the_administrator(self):
        scripts = os.path.join(self.dir, "scripts")
        # The answer: [22], the shell start notification, in Base64 JSON.
        executable(self.dir, "ssh", f'#!/bin/sh\ncat >> "{scripts}"\necho WzIyXQ==\n')
        w = live_all.Windows("user-target", self.log)
        w.account = "tester"
        w.after_logon = 0
        w.admin = live_all.Windows("admin-target", self.log, "gateway")
        self.assertEqual(w.wait_logon(time.monotonic()), "logon events [22], then 0 s")
        with open(scripts, encoding="ascii") as f:
            text = f.read()
        self.assertIn("Id = 22, 25", text)
        self.assertIn(base64.b64encode(b"tester").decode(), text)

    def test_without_an_administrator_the_run_waits_a_fixed_time(self):
        w = live_all.Windows("user-target", self.log)
        w.logon_quiet = 0
        self.assertIn("no administrator", w.wait_logon(time.monotonic()))

    def test_a_sign_out_waits_until_quser_lists_no_session(self):
        # quser shows the session twice more, then no longer.
        count = os.path.join(self.dir, "count")
        executable(
            self.dir,
            "ssh",
            "#!/bin/sh\nscript=$(cat)\n"
            'case "$script" in\n'
            "  *Start-Process*) echo 'logged off 3';;\n"
            f'  *quser*) echo x >> "{count}"; echo " USERNAME SESSIONNAME ID STATE";\n'
            f'    if [ $(($(wc -l < "{count}"))) -le 2 ]; then echo " tester 3 Disc"; fi;;\n'
            "  *) echo ready;;\nesac\n",
        )
        w = live_all.Windows("lab", self.log)
        w.account = "tester"
        w.quiet = 0
        old = live_all.time.sleep
        live_all.time.sleep = lambda s: None
        try:
            self.assertEqual(w.logoff_rdp(), "logged off 3")
        finally:
            live_all.time.sleep = old
        with open(count, encoding="utf-8") as f:
            self.assertEqual(len(f.readlines()), 3)

    def test_a_write_is_not_tried_again(self):
        executable(self.dir, "ssh", "#!/bin/sh\nexec sleep 30\n")
        w = live_all.Windows("lab", self.log)
        with self.assertRaises(RuntimeError):
            w.ps("'x'", 1)
        self.log.flush()
        with open(self.log_path, encoding="utf-8") as f:
            self.assertNotIn("trying again", f.read())


FAKE_APP = """import sys
sys.stdin.readline()  # the password
for line in ('EVENT {"event":"clip_ready","caps_sent":0}', 'EVENT {"event":"frame","n":1}',
             'APP {"what":"first_frame","ms":5}'):
    print(line, flush=True)
for cmd in sys.stdin:
    if cmd.strip() == "end":
        print('APP {"what":"ended","exit":0,"partials":0,"folder_left":false}', flush=True)
        break
"""


class ProbeEvents(unittest.TestCase):
    def test_a_session_starts_after_a_gap(self):
        work = tempfile.mkdtemp(prefix="leyline-p6-test.")
        cfg = types.SimpleNamespace(
            work=work,
            app=executable(work, "fake-app", f"#!{sys.executable}\n" + FAKE_APP),
            helper="h",
            profile="p",
            host="h",
            port=3389,
            user="u",
            fingerprint="f",
            gateway=None,
        )
        old = live_all.Probe.gap
        live_all.Probe.gap = 1.0
        try:
            live_all.Probe(cfg, bytearray(b"x"), "one").finish()
            ended = time.monotonic()
            p = live_all.Probe(cfg, bytearray(b"x"), "two")
            self.assertGreaterEqual(p.t0 - ended, 0.9)
            p.finish()
        finally:
            live_all.Probe.gap = old

    def test_event_lines_are_kept_without_frames(self):
        work = tempfile.mkdtemp(prefix="leyline-p6-test.")
        cfg = types.SimpleNamespace(
            work=work,
            app=executable(work, "fake-app", f"#!{sys.executable}\n" + FAKE_APP),
            helper="h",
            profile="p",
            host="h",
            port=3389,
            user="u",
            fingerprint="f",
            gateway=None,
        )
        p = live_all.Probe(cfg, bytearray(b"secret"), "clipboard")
        self.assertTrue(p.wait_ev("clip_ready", 10))
        self.assertTrue(p.wait_app("first_frame", 10))
        self.assertEqual(p.finish().get("exit"), 0)
        with open(os.path.join(work, "probe-clipboard.events"), encoding="utf-8") as f:
            text = f.read()
        self.assertIn('EVENT {"event":"clip_ready"', text)
        self.assertIn('APP {"what":"ended"', text)
        self.assertNotIn('"event":"frame"', text)
        self.assertNotIn("secret", text)

    def test_waits_for_frames_end_when_the_session_ended(self):
        work = tempfile.mkdtemp(prefix="leyline-p6-test.")
        cfg = types.SimpleNamespace(
            work=work,
            app=executable(work, "fake-app", f"#!{sys.executable}\nimport sys\nsys.stdin.readline()\n"),
            helper="h",
            profile="p",
            host="h",
            port=3389,
            user="u",
            fingerprint="f",
            gateway=None,
        )
        p = live_all.Probe(cfg, bytearray(b"x"), "gone")
        p.p.wait(5)
        t0 = time.monotonic()
        self.assertIsNone(p.next_frame(time.time(), 15))
        self.assertIsNone(p.settled(time.time(), 2.0, 15))
        self.assertLess(time.monotonic() - t0, 2)
        p.finish(1)

    def test_the_logon_hook_runs_once_after_the_first_connection(self):
        work = tempfile.mkdtemp(prefix="leyline-p6-test.")
        fake = FAKE_APP.replace("'APP {", '\'EVENT {"event":"connected"}\', \'APP {', 1)
        cfg = types.SimpleNamespace(
            work=work,
            app=executable(work, "fake-app", f"#!{sys.executable}\n" + fake),
            helper="h",
            profile="p",
            host="h",
            port=3389,
            user="u",
            fingerprint="f",
            gateway=None,
        )
        p = live_all.Probe(cfg, bytearray(b"x"), "hook")
        calls = []
        p.on_connected = calls.append
        self.assertTrue(p.connected(10))
        self.assertTrue(p.connected(10))
        p.finish()
        self.assertEqual(calls, [p])


if __name__ == "__main__":
    unittest.main()
