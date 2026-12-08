"""Offline tests of live_all.py: no lab, no network. run.sh runs them.

They cover the parts of the unattended run that the second live run on
2026-12-08 showed wrong: the HTML check, verdicts that passed without
data, an SSH call that hung without saying which, and event lines that
were not kept.
"""

import base64
import importlib.util
import os
import stat
import sys
import tempfile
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

    def test_nothing_on_the_clipboard(self):
        self.assertEqual(live_all.cf_html(None), ("", True, 0))


class Verdicts(unittest.TestCase):
    def test_no_devices_needs_both_lists(self):
        self.assertFalse(live_all.no_devices_verdict({}))
        self.assertFalse(live_all.no_devices_verdict({"error": "x", "before_exists": False}))
        self.assertFalse(live_all.no_devices_verdict({"devices": [], "devices_error": "denied"}))
        self.assertFalse(live_all.no_devices_verdict({"devices": ["Printer: x"], "printers": []}))
        self.assertTrue(live_all.no_devices_verdict({"devices": [], "printers": []}))

    def test_removed_drive_needs_a_request_to_pass(self):
        self.assertIsNone(live_all.removed_drive_verdict(True, True, []))
        self.assertTrue(live_all.removed_drive_verdict(True, True, [3]))
        self.assertFalse(live_all.removed_drive_verdict(False, True, [3]))
        self.assertFalse(live_all.removed_drive_verdict(True, False, []))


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


if __name__ == "__main__":
    unittest.main()
