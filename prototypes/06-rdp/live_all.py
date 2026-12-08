"""Prototype 6: every live check against a lab server, unattended.

Run by ./run.sh live-all, outside herdr, by the person responsible for the
lab. Standard library only. See third-slice.md, "The unattended live run".

The Mac side drives RdpProbe --live --machine: one process per session,
commands on its standard input, events on its standard output. The Windows
side runs PowerShell over OpenSSH as the test user. An SSH logon is not the
RDP session, so whatever needs the session's clipboard or desktop runs as a
scheduled task with an interactive logon of the same user, which Windows
starts inside the user's interactive (RDP) session.

The password is read once, without echo (or as the first line of standard
input), kept in one bytearray, written to each RdpProbe's standard input,
and zeroed at the end. It never goes into arguments, the environment or a
file. Nothing about the lab (host, address, user, fingerprint) is written
into results.md.
"""

import argparse
import base64
import contextlib
import datetime
import getpass
import glob
import hashlib
import json
import os
import random
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata

TEXT = "Zażółć gęślą jaźń. Ελληνικά, 日本語, emoji 🙂"
HTML = "<b>Zażółć</b> <i>gęślą</i> jaźń"
DENIED_CLASSES = ("Printer", "PrintQueue", "SmartCardReader", "Ports", "USB", "AudioEndpoint", "Camera", "Image")


def b64(s):
    return base64.b64encode(s.encode()).decode()


def nfc(s):
    return unicodedata.normalize("NFC", s)


class Results:
    """Rows for results.md; every detail is scrubbed of the lab's names."""

    def __init__(self, secrets):
        self.rows = []
        self.secrets = [s for s in secrets if s]

    def scrub(self, text):
        text = str(text)
        for s in self.secrets:
            text = text.replace(s, "<lab>")
        return text

    def add(self, rid, area, test, ok, detail):
        result = "INFO" if ok is None else ("PASS" if ok else "FAIL")
        detail = self.scrub(detail)
        self.rows.append((rid, area, test, result, detail))
        print(f"{result}\t{rid}\t{test}\t{detail}", flush=True)


# ---- the Windows side -------------------------------------------------------

# Runs the script that arrives on standard input. Its text stays ASCII:
# everything else travels in Base64, because PowerShell 5.1 reads standard
# input in the console's code page.
BOOT = "iex ([Console]::In.ReadToEnd())"

START_TASK = r"""
$ErrorActionPreference = 'Stop'
$d = Join-Path $env:LOCALAPPDATA 'LeylineP6'
New-Item -ItemType Directory -Force $d | Out-Null
$name = '@NAME@'
$ps1 = Join-Path $d "$name.ps1"
$out = Join-Path $d "$name.json"
Remove-Item -Force -ErrorAction SilentlyContinue $out
$text = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('@SCRIPT@'))
[IO.File]::WriteAllText($ps1, $text, (New-Object Text.UTF8Encoding $true))
$arg = "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ps1`" -Out `"$out`" -Dir `"$d`""
$a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$p = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
$s = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
  -ExecutionTimeLimit (New-TimeSpan -Minutes 20)
Register-ScheduledTask -TaskName "LeylineP6-$name" -Action $a -Principal $p -Settings $s -Force | Out-Null
Start-ScheduledTask -TaskName "LeylineP6-$name"
'started'
"""

TASK_RESULT = r"""
$d = Join-Path $env:LOCALAPPDATA 'LeylineP6'
$out = Join-Path $d '@NAME@.json'
$end = (Get-Date).AddSeconds(@TIMEOUT@)
while (-not (Test-Path $out) -and (Get-Date) -lt $end) { Start-Sleep -Milliseconds 300 }
if (Test-Path $out) { [Convert]::ToBase64String([IO.File]::ReadAllBytes($out)) }
else { [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('{"timeout":true}')) }
Unregister-ScheduledTask -TaskName 'LeylineP6-@NAME@' -Confirm:$false -ErrorAction SilentlyContinue
"""

# Folders on the server, as PowerShell expressions (ASCII only).
IN_DIR = '"$env:LOCALAPPDATA\\LeylineP6\\in"'
OUT_DIR = '"$env:LOCALAPPDATA\\LeylineP6\\out"'
CRASH_DIR = '"$env:LOCALAPPDATA\\LeylineP6\\crash"'


def clip_set(kind, value="", root=""):
    return SESSION_CLIP_SET.replace("@KIND@", kind).replace("@VALUE@", b64(value)).replace("@ROOT@", root or "''")


# Every in-session script starts with this and sets $r; the result file is
# written whole, then renamed, so a reader never sees half of it.
TASK_HEAD = r"""
param([string]$Out, [string]$Dir)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
function U([string]$s) { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($s)) }
function Done($r) {
  $j = $r | ConvertTo-Json -Depth 6 -Compress
  [IO.File]::WriteAllText("$Out.tmp", $j, (New-Object Text.UTF8Encoding $false))
  Move-Item -Force "$Out.tmp" $Out
}
function Marker([string]$n) { Test-Path (Join-Path $Dir $n) }
$r = @{}
try {
"""
TASK_TAIL = r"""
} catch { $r.error = "$_" }
Done $r
"""

# Clipboard: what the session's clipboard holds now. GetText blocks until
# rdpclip fetched the data from the client.
SESSION_CLIP_GET = r"""
$c = [System.Windows.Forms.Clipboard]
$r.formats = @($c::GetDataObject().GetFormats())
$r.text = $c::GetText([System.Windows.Forms.TextDataFormat]::UnicodeText)
$r.html = $c::GetText([System.Windows.Forms.TextDataFormat]::Html)
$img = $c::GetImage()
if ($img) { $r.image = @{ w = $img.Width; h = $img.Height; p00 = $img.GetPixel(0, 0).ToArgb() } }
"""

SESSION_CLIP_SET = r"""
$kind = '@KIND@'
if ($kind -eq 'text') { Set-Clipboard -Value (U '@VALUE@') }
elseif ($kind -eq 'html') { Set-Clipboard -AsHtml -Value (U '@VALUE@') }
elseif ($kind -eq 'image') {
  $b = New-Object System.Drawing.Bitmap 64, 32
  for ($x = 0; $x -lt 64; $x++) { for ($y = 0; $y -lt 32; $y++) {
    $b.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, $x * 4, $y * 8, 96)) } }
  [System.Windows.Forms.Clipboard]::SetImage($b)
}
elseif ($kind -eq 'files') { Set-Clipboard -Path (Get-ChildItem -Force @ROOT@).FullName }
elseif ($kind -eq 'clear') { [System.Windows.Forms.Clipboard]::Clear() }
$r.ok = $true
"""

# Pastes the clipboard's files into a new folder through the shell, as
# Explorer does, then waits until the expected number of files arrived.
SESSION_PASTE_FILES = r"""
$dest = @DEST@
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $dest
New-Item -ItemType Directory -Force $dest | Out-Null
$shell = New-Object -ComObject Shell.Application
$t0 = Get-Date
$shell.Namespace($dest).Self.InvokeVerb('Paste')
$want = @WANT@
$end = (Get-Date).AddSeconds(@TIMEOUT@)
$last = -1; $same = 0
while ((Get-Date) -lt $end) {
  Start-Sleep -Milliseconds 500
  $n = @(Get-ChildItem -Recurse -File -Force $dest).Count
  if ($n -ge $want -and $n -eq $last) { $same++ } else { $same = 0 }
  if ($same -ge 4) { break }
  $last = $n
}
$r.files = @(Get-ChildItem -Recurse -File -Force $dest).Count
$r.seconds = ((Get-Date) - $t0).TotalSeconds
"""

# The redirection switch: a file open on the drive and a copy from it,
# running when the app turns redirection off (marker "switched").
SESSION_DRIVE = r"""
$root = '\\tsclient\Leyline'
$r.before_exists = Test-Path $root
$doc = [IO.File]::Open("$root\doc.txt", 'Open', 'Read', 'ReadWrite')
$buf = New-Object byte[] 65536
$r.doc_first_read = $doc.Read($buf, 0, 4096)
$big = [IO.File]::OpenRead("$root\big.bin")
$copied = 0; $switched = $false
[IO.File]::WriteAllText((Join-Path $Dir 'drive-running'), 'x')
$end = (Get-Date).AddSeconds(120)
try {
  while ((Get-Date) -lt $end) {
    $n = $big.Read($buf, 0, $buf.Length)
    if ($n -le 0) { break }
    $copied += $n
    if (-not $switched -and (Marker 'switched')) { $switched = $true; $r.copied_at_switch = $copied }
    Start-Sleep -Milliseconds 20
  }
  $r.copy = 'complete'
} catch { $r.copy = "stopped: $($_.Exception.InnerException.Message)$($_.Exception.Message)" }
$r.copied = $copied
while (-not (Marker 'switched') -and (Get-Date) -lt $end) { Start-Sleep -Milliseconds 200 }
Start-Sleep -Seconds 2
try { $r.doc_read_after = $doc.Read($buf, 0, 4096) } catch { $r.doc_read_after = "error: $($_.Exception.Message)" }
try { $doc.Close(); $big.Close() } catch {}
$r.after_exists = Test-Path $root
try { Get-ChildItem $root -ErrorAction Stop | Out-Null; $r.after_list = 'listed' }
catch { $r.after_list = "error: $($_.Exception.Message)" }
$r.clip_text = [System.Windows.Forms.Clipboard]::GetText()
$r.clip_formats = @([System.Windows.Forms.Clipboard]::GetDataObject().GetFormats())
$r.devices = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
  Where-Object { $_.Class -in @('@CLASSES@'.Split(',')) -and
                 ($_.FriendlyName -match 'Remote|Redirected|RDP|TS' -or $_.InstanceId -match 'TS_|RDP|TERMINPUT') } |
  ForEach-Object { "$($_.Class): $($_.FriendlyName)" })
$r.printers = @(Get-Printer -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'redirected' } |
  ForEach-Object { $_.Name })
"""

# A window to draw in for @SECONDS@ s: a moving gradient (as a video), a
# long text that scrolls, and the window moving (as a drag), in turn.
SESSION_ANIMATE = r"""
$f = New-Object System.Windows.Forms.Form
$f.FormBorderStyle = 'None'; $f.StartPosition = 'Manual'
$f.Location = New-Object System.Drawing.Point 0, 0
$f.Size = New-Object System.Drawing.Size 960, 640
$f.TopMost = $true
$box = New-Object System.Windows.Forms.TextBox
$box.Multiline = $true; $box.ScrollBars = 'Vertical'; $box.Dock = 'Fill'; $box.Visible = $false
$box.Text = (1..3000 | ForEach-Object { "Line $_ of a long page to scroll through, with some words." }) -join "`r`n"
$f.Controls.Add($box)
$script:k = 0
$t0 = Get-Date
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 16
$timer.Add_Tick({
  $s = ((Get-Date) - $t0).TotalSeconds
  $phase = [int][Math]::Floor($s / (@SECONDS@ / 3))
  $script:k++
  if ($phase -eq 0) { $box.Visible = $false; $f.Invalidate() }
  elseif ($phase -eq 1) {
    $box.Visible = $true
    $box.SelectionStart = ($script:k * 400) % $box.TextLength
    $box.ScrollToCaret()
  }
  elseif ($phase -eq 2) {
    $f.Location = New-Object System.Drawing.Point (($script:k * 7) % 200), (($script:k * 3) % 100)
  }
  else { $timer.Stop(); $f.Close() }
})
$f.Add_Paint({ param($s, $e)
  $c = [System.Drawing.Color]::FromArgb(255, ($script:k * 5) % 256, ($script:k * 3) % 256, 128)
  $b = New-Object System.Drawing.Drawing2D.LinearGradientBrush $f.ClientRectangle, $c,
    ([System.Drawing.Color]::Black), (($script:k * 4) % 360)
  $e.Graphics.FillRectangle($b, $f.ClientRectangle)
  $font = New-Object System.Drawing.Font 'Segoe UI', 40
  $e.Graphics.DrawString("frame $($script:k)", $font, [System.Drawing.Brushes]::White, 40, 40)
})
$f.Add_Shown({ [IO.File]::WriteAllText((Join-Path $Dir 'animate-ready'), 'x'); $timer.Start() })
[System.Windows.Forms.Application]::Run($f)
$r.ticks = $script:k
"""

# A text box at a known place for @SECONDS@ s; its text is the result.
SESSION_TYPE = r"""
$f = New-Object System.Windows.Forms.Form
$f.StartPosition = 'Manual'; $f.Location = New-Object System.Drawing.Point 100, 100
$f.Size = New-Object System.Drawing.Size 640, 240; $f.TopMost = $true; $f.Text = 'Leyline P6 input'
$box = New-Object System.Windows.Forms.TextBox
$box.Multiline = $true; $box.Dock = 'Fill'; $box.Font = New-Object System.Drawing.Font 'Consolas', 14
$f.Controls.Add($box)
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = @SECONDS@ * 1000
$timer.Add_Tick({ $timer.Stop(); $f.Close() })
$f.Add_Shown({
  $f.Activate(); $box.Focus()
  [IO.File]::WriteAllText((Join-Path $Dir 'type-ready'), 'x'); $timer.Start()
})
[System.Windows.Forms.Application]::Run($f)
$r.text_b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($box.Text))
$r.layout = (Get-Culture).KeyboardLayoutId
$r.input_languages = @([System.Windows.Forms.InputLanguage]::InstalledInputLanguages |
  ForEach-Object { $_.Culture.Name + ' ' + $_.LayoutName })
"""

# The server's own test tree, with hashes (by relative path).
SERVER_TREE = r"""
$root = @ROOT@
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $root
$rnd = New-Object Random 6
function W([string]$rel, [int]$n) {
  $p = Join-Path $root $rel
  New-Item -ItemType Directory -Force (Split-Path $p) | Out-Null
  $b = New-Object byte[] $n; $rnd.NextBytes($b); [IO.File]::WriteAllBytes($p, $b)
}
foreach ($e in (U '@NAMES@' | ConvertFrom-Json)) { W $e.rel $e.size }
$r = @{}
Get-ChildItem -Recurse -File -Force $root | ForEach-Object {
  $rel = $_.FullName.Substring($root.Length + 1).Replace('\', '/')
  $r[$rel] = (Get-FileHash -Algorithm SHA256 $_.FullName).Hash.ToLower()
}
"""

HASH_TREE = r"""
$root = @ROOT@
$r = @{}
if (Test-Path $root) {
  Get-ChildItem -Recurse -File -Force $root | ForEach-Object {
    $rel = $_.FullName.Substring($root.Length + 1).Replace('\', '/')
    $r[$rel] = (Get-FileHash -Algorithm SHA256 $_.FullName).Hash.ToLower()
  }
}
"""

LOGONS = r"""
$since = [DateTime]::Parse((U '@SINCE@'), $null, 'RoundtripKind')
$me = $env:USERNAME
$r = @(Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = 4624, 4625; StartTime = $since } -ErrorAction Stop |
  ForEach-Object {
    $x = [xml]$_.ToXml(); $d = @{}
    foreach ($n in $x.Event.EventData.Data) { $d[$n.Name] = $n.'#text' }
    if ($d.TargetUserName -eq $me) {
      @{ id = $_.Id; type = [int]$d.LogonType; process = "$($d.LogonProcessName)".Trim();
         package = $d.AuthenticationPackageName; time = $_.TimeCreated.ToUniversalTime().ToString('o') }
    }
  })
"""


class Windows:
    """PowerShell on the lab server over OpenSSH, as the test user."""

    def __init__(self, target, log):
        self.target = target
        self.log = log

    def ps(self, script, timeout=120):
        enc = base64.b64encode(BOOT.encode("utf-16-le")).decode()
        cmd = [
            "ssh",
            "-o",
            "BatchMode=yes",
            "-o",
            "ConnectTimeout=15",
            self.target,
            f"powershell -NoProfile -NonInteractive -EncodedCommand {enc}",
        ]
        p = subprocess.run(cmd, input=script.encode("ascii"), capture_output=True, timeout=timeout, check=False)
        self.log.write(f"--- ssh rc={p.returncode}\n{p.stderr.decode(errors='replace')}\n")
        self.log.flush()
        if p.returncode != 0:
            raise RuntimeError(
                f"PowerShell over SSH failed ({p.returncode}): {p.stderr.decode(errors='replace')[-400:]}"
            )
        return p.stdout.decode(errors="replace").strip()

    def ps_json(self, body, timeout=120):
        """Runs body, which sets $r, and returns $r."""
        script = (
            "$ErrorActionPreference = 'Stop'\n"
            "function U([string]$s) { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($s)) }\n"
            "$r = $null\n" + body + "\n$j = ConvertTo-Json -InputObject $r -Depth 6 -Compress\n"
            "[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($j))\n"
        )
        out = self.ps(script, timeout).splitlines()
        return json.loads(base64.b64decode(out[-1]).decode("utf-8-sig")) if out else None

    def start_task(self, name, body):
        script = TASK_HEAD + body + TASK_TAIL
        s = START_TASK.replace("@NAME@", name).replace("@SCRIPT@", base64.b64encode(script.encode()).decode())
        return self.ps(s)

    def task_result(self, name, timeout):
        s = TASK_RESULT.replace("@NAME@", name).replace("@TIMEOUT@", str(int(timeout)))
        out = self.ps(s, timeout + 60).splitlines()
        return json.loads(base64.b64decode(out[-1]).decode("utf-8-sig")) if out else {"timeout": True}

    def in_session(self, name, body, timeout=60):
        self.start_task(name, body)
        return self.task_result(name, timeout)

    def marker(self, name, present=True):
        verb = "New-Item -Force -ItemType File" if present else "Remove-Item -Force -ErrorAction SilentlyContinue"
        self.ps(
            "$d = Join-Path $env:LOCALAPPDATA 'LeylineP6'; New-Item -ItemType Directory -Force $d | Out-Null; "
            f"{verb} (Join-Path $d '{name}') | Out-Null"
        )

    def wait_marker(self, name, timeout):
        s = (
            f"$p = Join-Path (Join-Path $env:LOCALAPPDATA 'LeylineP6') '{name}'; "
            f"$end = (Get-Date).AddSeconds({int(timeout)}); "
            "while (-not (Test-Path $p) -and (Get-Date) -lt $end) { Start-Sleep -Milliseconds 200 }; Test-Path $p"
        )
        return self.ps(s, timeout + 60).splitlines()[-1].strip() == "True"

    def now(self):
        return self.ps("(Get-Date).ToUniversalTime().ToString('o')").splitlines()[-1].strip()

    def logons(self, since):
        return self.ps_json(LOGONS.replace("@SINCE@", b64(since))) or []

    def sessions(self):
        return self.ps("quser 2>&1 | Out-String")

    def logoff_rdp(self):
        """Signs out the user's RDP sessions (not the SSH one)."""
        return self.ps(
            "quser 2>$null | Select-Object -Skip 1 | ForEach-Object { $c = ($_.Trim() -split '\\s+'); "
            "$id = $c | Where-Object { $_ -match '^\\d+$' } | Select-Object -First 1; "
            'if ($id) { logoff $id; "logged off $id" } }'
        )

    def cleanup(self):
        self.ps(
            "Get-ScheduledTask -TaskName 'LeylineP6-*' -ErrorAction SilentlyContinue | "
            "Unregister-ScheduledTask -Confirm:$false -ErrorAction SilentlyContinue; "
            "Remove-Item -Recurse -Force -ErrorAction SilentlyContinue (Join-Path $env:LOCALAPPDATA 'LeylineP6')"
        )


def rdp_logons(events):
    """The RDP sign-ins among the user's logon events: NLA's network logon
    (NtLmSsp), the interactive one (type 10) and a reconnection (type 7).
    The SSH logons of this run are left out."""
    out = {"4624": 0, "4625": 0, "types": []}
    for e in events or []:
        rdp = e.get("type") in (7, 10) or "NtLmSsp" in (e.get("process") or "")
        if e.get("id") == 4625:
            out["4625"] += 1
            out["types"].append(f"4625/{e.get('type')}")
        elif rdp:
            out["4624"] += 1
            out["types"].append(f"4624/{e.get('type')}")
    return out


# ---- the Mac side -----------------------------------------------------------


class Probe:
    """One RdpProbe --live --machine process: one session."""

    def __init__(self, cfg, password, name, extra=(), store="memory"):
        self.name = name
        self.lines = []
        self.lock = threading.Lock()
        self.downloads = os.path.join(cfg.work, f"downloads-{name}")
        os.makedirs(self.downloads, exist_ok=True)
        argv = [
            cfg.app,
            "--live",
            "--machine",
            "--helper",
            cfg.helper,
            "--profile",
            cfg.profile,
            "--host",
            cfg.host,
            "--port",
            str(cfg.port),
            "--user",
            cfg.user,
            "--fingerprint",
            cfg.fingerprint,
            "--downloads",
            self.downloads,
            "--clipboard-store",
            store,
            *extra,
        ]
        # Lives as long as the process; finish() closes it.
        self.stderr = open(os.path.join(cfg.work, f"probe-{name}.log"), "wb")  # noqa: SIM115
        self.p = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.stderr)
        # The password from the bytearray itself, so Python makes no copy.
        self.p.stdin.write(memoryview(password))
        self.p.stdin.write(b"\n")
        self.p.stdin.flush()
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for raw in self.p.stdout:
            line = raw.decode(errors="replace").rstrip("\n")
            kind, _, rest = line.partition(" ")
            if kind not in ("EVENT", "APP"):
                continue
            try:
                obj = json.loads(rest)
            except ValueError:
                continue
            with self.lock:
                self.lines.append((time.monotonic(), kind, obj))

    def send(self, cmd):
        try:
            self.p.stdin.write((cmd + "\n").encode())
            self.p.stdin.flush()
        except (BrokenPipeError, ValueError):
            pass

    def items(self, kind, name):
        key = "event" if kind == "EVENT" else "what"
        with self.lock:
            return [o for _, k, o in self.lines if k == kind and o.get(key) == name]

    def ev(self, name):
        return self.items("EVENT", name)

    def app(self, name):
        return self.items("APP", name)

    def wait(self, cond, timeout):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            r = cond()
            if r:
                return r
            if self.p.poll() is not None and not cond():
                time.sleep(0.3)
                return cond()
            time.sleep(0.1)
        return cond()

    def wait_ev(self, name, timeout, after=0):
        return self.wait(lambda: (self.ev(name)[after:] or [None])[0], timeout)

    def wait_app(self, name, timeout, after=0):
        return self.wait(lambda: (self.app(name)[after:] or [None])[0], timeout)

    def connected(self, timeout=60):
        return self.wait(lambda: self.ev("connected") or self.ev("ended"), timeout) and bool(self.ev("connected"))

    def fps_since(self, t0):
        with self.lock:
            v = [o["fps"] for t, k, o in self.lines if k == "APP" and o.get("what") == "fps" and t >= t0]
        return v

    def finish(self, timeout=30):
        """Ends the session from the app if it still runs; returns the app's
        'ended' record."""
        if self.p.poll() is None and not self.app("ended"):
            self.send("end")
        self.wait(lambda: self.app("ended"), timeout)
        with contextlib.suppress(OSError):
            self.p.stdin.close()
        try:
            self.p.wait(10)
        except subprocess.TimeoutExpired:
            self.p.kill()
        self.stderr.close()
        return (self.app("ended") or [{}])[0]


def mac_tree(root, big):
    """The Mac's test tree, as in the synthetic tests (K7)."""
    rnd = random.Random(7)  # noqa: S311 - repeatable test data, not a secret

    def w(rel, n):
        p = os.path.join(root, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "wb") as f:
            f.write(rnd.randbytes(n))

    w("zażółć gęślą jaźń.txt", 300_000)
    w("folder/sub/deeper/żółw.bin", 100_000)
    w("folder/sub/日本語 Ελληνικά.txt", 5_000)
    for i in range(1000):
        w(f"many/{i:04d}.txt", 200 + i % 50)
    if big:
        # Over 4 GB, so that the 64-bit file size and offsets are used.
        p = os.path.join(root, "big-4.1GB.bin")
        with open(p, "wb") as f:
            for _ in range(4100):
                f.write(rnd.randbytes(1 << 20))
    return hashes(root)


def hashes(root):
    out = {}
    for d, _, files in os.walk(root):
        for n in files:
            p = os.path.join(d, n)
            h = hashlib.sha256()
            with open(p, "rb") as f:
                for chunk in iter(lambda: f.read(1 << 20), b""):
                    h.update(chunk)
            out[nfc(os.path.relpath(p, root))] = h.hexdigest()
    return out


def bmp(path):
    """A 64 x 32 BMP, 32 bits per pixel, as the app's DIB source."""
    w, h = 64, 32
    pixels = b"".join(struct.pack("<BBBB", 96, y * 8, x * 4, 255) for y in range(h) for x in range(w))
    info = struct.pack("<IiiHHIIiiII", 40, w, h, 1, 32, 0, len(pixels), 2835, 2835, 0, 0)
    head = struct.pack("<2sIHHI", b"BM", 14 + 40 + len(pixels), 0, 0, 54)
    with open(path, "wb") as f:
        f.write(head + info + pixels)


def compare(a, b):
    a = {nfc(k): v for k, v in a.items()}
    b = {nfc(k): v for k, v in b.items()}
    same = sum(1 for k in a if b.get(k) == a[k])
    return same, len(a), sorted(set(a) ^ set(b))[:5]


# ---- the checks ---------------------------------------------------------------


class Run:
    def __init__(self, cfg, password, win, res):
        self.cfg = cfg
        self.password = password
        self.win = win
        self.res = res

    def probe(self, name, extra=()):
        return Probe(self.cfg, self.password, name, extra)

    def logons_since(self, t):
        if not self.win:
            return None
        try:
            return rdp_logons(self.win.logons(t))
        except RuntimeError as e:
            return {"error": str(e)[-200:]}

    def server_time(self):
        return self.win.now() if self.win else datetime.datetime.now(datetime.UTC).isoformat()

    # -- the Mac without a GUI login
    def headless(self):
        manager = subprocess.run(
            ["launchctl", "managername"], capture_output=True, text=True, check=False
        ).stdout.strip()
        pb = subprocess.run(["pbcopy"], input=b"leyline-p6", capture_output=True, check=False).returncode == 0
        disp = subprocess.run(
            ["system_profiler", "SPDisplaysDataType"], capture_output=True, text=True, check=False
        ).stdout
        attached = "Resolution:" in disp
        self.res.add(
            "V0",
            "mac",
            "Where RdpProbe runs: session type, display, pasteboard",
            None,
            f"launchctl session: {manager}; a display attached: {attached}; "
            f"the Mac's pasteboard reachable (pbcopy): {pb}. "
            f"Without it the app's clipboard in memory stands in (--clipboard-store memory).",
        )
        self.pasteboard = pb

    # -- one session, the logons, a clean end
    def session_and_end(self):
        t = self.server_time()
        p = self.probe("session")
        ok = p.connected()
        first = p.wait_app("first_frame", 20) or {}
        time.sleep(6)
        p.send("end")
        end = p.wait_app("end", 20) or {}
        ended = p.finish()
        time.sleep(3)
        sessions = self.win.sessions() if self.win else "-"
        disc = "Disc" in sessions
        logons = self.logons_since(t)
        self.res.add(
            "V1",
            "session",
            "A session, its first frame, and one sign-in at the server",
            ok and (logons is None or (logons.get("4625") == 0 and logons.get("4624", 0) >= 1)),
            f"connected: {ok}; first frame after {first.get('ms', '-')} ms; server logons for the user: {logons}",
        )
        self.res.add(
            "V2",
            "end",
            "The app ends the session: the helper exits, its folder "
            "and the password are gone, the server sees a disconnected session",
            end.get("exit") == 0
            and not end.get("killed")
            and not ended.get("folder_left")
            and ended.get("partials") == 0
            and (self.win is None or disc),
            f"helper exit {end.get('exit')} after {end.get('ms')} ms, killed: {end.get('killed')}; "
            f'helper folder left: {ended.get("folder_left")}; window: "{ended.get("window", "")}"; '
            f"server session disconnected (quser 'Disc'): {disc if self.win else 'not checked'}",
        )
        if self.win:
            out = self.win.logoff_rdp()
            self.res.add(
                "V2b",
                "end",
                "The disconnected session is signed out by the run",
                None,
                out.replace("\n", "; ") or "none",
            )

    # -- clipboard
    def clipboard(self):
        if not self.win:
            self.res.add("V3", "clipboard", "Clipboard both ways", None, "not checked: no SSH to the server")
            return
        w = self.win
        p = self.probe("clipboard", ["--check", "clipboard"])
        if not p.connected():
            self.res.add("V3", "clipboard", "Clipboard both ways", False, "no session")
            p.finish()
            return
        try:
            # Mac -> server: text, HTML, an image.
            img = os.path.join(self.cfg.work, "image.bmp")
            bmp(img)
            p.send("local text " + TEXT.encode().hex())
            p.send("local html " + HTML.encode().hex())
            p.send("local dib " + img)
            p.wait_app("local", 5, after=2)
            p.send("offer")
            time.sleep(2)
            got = w.in_session("clipget", SESSION_CLIP_GET, 60)
            html = got.get("html") or ""
            try:
                html_fixed = html.encode("latin-1").decode("utf-8")
            except (UnicodeError, AttributeError):
                html_fixed = html
            self.res.add(
                "V3",
                "clipboard",
                "Text with Polish, Greek, Japanese and an emoji from the Mac reaches the server unchanged",
                got.get("text") == TEXT,
                f"server read: {got.get('text')!r}; formats: {got.get('formats')}",
            )
            self.res.add(
                "V4",
                "clipboard",
                "HTML from the Mac reaches the server",
                HTML in html or HTML in html_fixed,
                f"fragment found: {HTML in html}, after UTF-8 repair: {HTML in html_fixed}; {len(html)} characters",
            )
            image = got.get("image") or {}
            self.res.add(
                "V5",
                "clipboard",
                "An image from the Mac reaches the server",
                image.get("w") == 64 and image.get("h") == 32,
                f"server image: {image}",
            )
            # server -> Mac
            for rid, kind, value, check in (
                ("V6", "text", TEXT, lambda g: g.get("value") == TEXT),
                ("V7", "html", HTML, lambda g: g.get("value") == HTML),
                ("V8", "image", "", lambda g: g.get("width") == 64 and abs(g.get("height", 0)) == 32),
            ):
                n = len(p.ev("clip_remote_formats"))
                w.in_session(f"clipset-{kind}", clip_set(kind, value), 30)
                p.wait_ev("clip_remote_formats", 10, after=n)
                fmt = "dib" if kind == "image" else kind
                p.send(f"paste {fmt}")
                p.wait_ev("clip_data", 15, after=len(p.ev("clip_data")) - 1)
                time.sleep(1)
                k = len(p.app("got"))
                p.send(f"got {fmt}")
                g = p.wait_app("got", 10, after=k) or {}
                self.res.add(
                    rid,
                    "clipboard",
                    f"{kind.capitalize()} from the server reaches the Mac",
                    bool(check(g)),
                    f"app received: {g}",
                )
            self.files(p, w)
        finally:
            ended = p.finish()
        self.res.add(
            "V13",
            "files",
            "After the clipboard session: no partial file and no helper folder left",
            ended.get("partials") == 0 and not ended.get("folder_left"),
            f"partials: {ended.get('partials')}; helper folder left: {ended.get('folder_left')}",
        )

    def files(self, p, w):
        tree = os.path.join(self.cfg.work, "tree")
        mine = mac_tree(tree, self.cfg.big)
        p.send("local files " + tree)
        p.wait_app("local", 5, after=len(p.app("local")) - 1)
        p.send("offer")
        time.sleep(2)
        wait = 1800 if self.cfg.big else 300
        paste = (
            SESSION_PASTE_FILES.replace("@DEST@", IN_DIR)
            .replace("@WANT@", str(len(mine)))
            .replace("@TIMEOUT@", str(wait))
        )
        got = w.in_session("pastefiles", paste, wait + 100)
        theirs = w.ps_json(HASH_TREE.replace("@ROOT@", IN_DIR), 1800) or {}
        same, total, diff = compare(mine, theirs)
        self.res.add(
            "V9",
            "files",
            "Files from the Mac reach the server byte for byte: one file, folders, 1,000 small files, non-ASCII names"
            + (", one file over 4 GB" if self.cfg.big else ""),
            same == total and total > 0,
            f"{same} of {total} equal (SHA-256); differing names: {diff}; server paste: {got}",
        )
        # server -> Mac
        names = [
            {"rel": r, "size": s}
            for r, s in (
                ("zażółć gęślą jaźń.txt", 300_000),
                ("folder/sub/deeper/żółw.bin", 100_000),
                ("folder/sub/日本語 Ελληνικά.txt", 5_000),
            )
        ]
        names += [{"rel": f"many/{i:04d}.txt", "size": 200 + i % 50} for i in range(1000)]
        theirs = w.ps_json(SERVER_TREE.replace("@ROOT@", OUT_DIR).replace("@NAMES@", b64(json.dumps(names))), 600) or {}
        n = len(p.ev("clip_remote_formats"))
        w.in_session("clipset-files", clip_set("files", root=OUT_DIR), 30)
        p.wait_ev("clip_remote_formats", 10, after=n)
        k = len(p.ev("clip_files_done"))
        p.send("paste files")
        done = p.wait_ev("clip_files_done", 900, after=k) or {}
        mine = hashes(p.downloads)
        same, total, diff = compare(theirs, mine)
        self.res.add(
            "V10",
            "files",
            "Files from the server reach the Mac byte for byte",
            same == total and total > 0,
            f"{done.get('result')}; {same} of {total} equal; differing names: {diff}",
        )
        # The Mac cancels a copy from the server.
        shutil.rmtree(p.downloads, ignore_errors=True)
        os.makedirs(p.downloads)
        k = len(p.ev("clip_files_done"))
        n = len(p.ev("clip_file_done"))
        p.send("paste files")
        p.wait_ev("clip_file_done", 60, after=n + 20)
        p.send("cancel")
        done = p.wait_ev("clip_files_done", 30, after=k) or {}
        part = len(glob.glob(os.path.join(p.downloads, "**", "*.part"), recursive=True))
        self.res.add(
            "V11",
            "files",
            "The Mac cancels a copy from the server: it stops and leaves no partial file",
            done.get("result") == "cancelled" and part == 0,
            f"{done.get('result')} after {done.get('files')} files; .part files left: {part}",
        )
        # The link drops during a copy: reconnection follows, the copy ends.
        shutil.rmtree(p.downloads, ignore_errors=True)
        os.makedirs(p.downloads)
        k = len(p.ev("clip_files_done"))
        n = len(p.ev("clip_file_done"))
        r = len(p.ev("reconnected"))
        p.send("paste files")
        p.wait_ev("clip_file_done", 60, after=n + 20)
        p.send("drop")
        done = p.wait_ev("clip_files_done", 30, after=k) or {}
        back = p.wait_ev("reconnected", 60, after=r)
        part = len(glob.glob(os.path.join(p.downloads, "**", "*.part"), recursive=True))
        self.res.add(
            "V12",
            "files",
            "The link drops during a copy: the copy ends without a partial file, and the session comes back",
            done.get("result") not in (None, "complete") and part == 0 and bool(back),
            f"copy: {done.get('result')}; .part files left: {part}; reconnected: {bool(back)}",
        )

    def pasteboard_text(self):
        if not getattr(self, "pasteboard", False) or not self.win:
            self.res.add(
                "V14",
                "clipboard",
                "Text through the Mac's own pasteboard (pbcopy, pbpaste)",
                None,
                "not checked: "
                + ("no GUI login, the pasteboard is not reachable" if self.win else "no SSH to the server"),
            )
            return
        p = Probe(self.cfg, self.password, "pasteboard", ["--check", "clipboard"], store="system")
        try:
            if not p.connected():
                raise RuntimeError("no session")
            subprocess.run(["pbcopy"], input=TEXT.encode(), check=False)
            p.send("offer")
            time.sleep(2)
            got = self.win.in_session("pbget", SESSION_CLIP_GET, 60)
            n = len(p.ev("clip_remote_formats"))
            self.win.in_session("pbset", clip_set("text", TEXT[::-1]), 30)
            p.wait_ev("clip_remote_formats", 10, after=n)
            p.send("paste text")
            time.sleep(3)
            back = subprocess.run(["pbpaste"], capture_output=True, check=False).stdout.decode()
            self.res.add(
                "V14",
                "clipboard",
                "Text through the Mac's own pasteboard (pbcopy, pbpaste)",
                None,
                f"Mac to server: {got.get('text') == TEXT}; server to Mac: {back == TEXT[::-1]}",
            )
        finally:
            p.finish()

    # -- the redirection switch
    def switch(self):
        if not self.win:
            self.res.add(
                "V15",
                "redirection",
                "The redirection switch in a live session",
                None,
                "not checked: no SSH to the server",
            )
            return
        w = self.win
        drive = os.path.join(self.cfg.work, "shared")
        os.makedirs(drive, exist_ok=True)
        with open(os.path.join(drive, "doc.txt"), "wb") as f:
            f.write(os.urandom(10_000))
        with open(os.path.join(drive, "big.bin"), "wb") as f:
            f.write(os.urandom(64 << 20))
        p = self.probe("switch", ["--check", "redirection", "--drive", drive])
        try:
            if not p.connected():
                raise RuntimeError("no session")
            p.wait_ev("clip_ready", 15)
            p.send("local text " + b"before the switch".hex())
            p.send("offer")
            time.sleep(2)
            before = w.in_session("switch-before", SESSION_CLIP_GET, 60)
            w.marker("switched", present=False)
            w.marker("drive-running", present=False)
            w.start_task("switch-drive", SESSION_DRIVE.replace("@CLASSES@", ",".join(DENIED_CLASSES)))
            running = w.wait_marker("drive-running", 60)
            time.sleep(1.5)
            p.send("off")
            off = p.wait_ev("redirection_off", 10) or {}
            w.marker("switched")
            after = w.task_result("switch-drive", 240)
            n = len(p.ev("clip_refused"))
            p.send("paste text")
            refused = p.wait_ev("clip_refused", 5, after=n)
            alive = p.p.poll() is None and not p.ev("ended")
            self.res.add(
                "V15",
                "redirection",
                "Before the switch: text to the server, and the drive is there",
                before.get("text") == "before the switch" and after.get("before_exists") is True,
                f"server clipboard: {before.get('text')!r}; \\\\tsclient\\Leyline "
                f"present: {after.get('before_exists')}; drive copy running: {running}",
            )
            self.res.add(
                "V16",
                "redirection",
                "After the switch: the server's clipboard is empty, the drive is gone, the copy and the open file stop",
                not after.get("clip_text")
                and after.get("after_exists") is False
                and str(after.get("copy", "")).startswith("stopped")
                and str(after.get("doc_read_after", "")).startswith("error"),
                f"clipboard text {after.get('clip_text')!r}, formats "
                f"{after.get('clip_formats')}; drive present: {after.get('after_exists')}, "
                f"listing: {after.get('after_list')}; copy: {after.get('copy')} "
                f"({after.get('copied_at_switch')} of {64 << 20} bytes "
                f"at the switch, {after.get('copied')} in all); open "
                f"file read after: {after.get('doc_read_after')}; helper: stand-in {off.get('stand_in')}",
            )
            self.res.add(
                "V17",
                "redirection",
                "The session survives requests for the removed drive (R9), and the Mac's paste is refused",
                alive and bool(refused),
                f"session running: {alive}; requests the stand-in answered: "
                f"{[e.get('major') for e in p.ev('removed_drive_request')]}; Mac paste refused: {bool(refused)}",
            )
            self.res.add(
                "V18",
                "redirection",
                "No redirected printer, smart card, port, USB device, camera or microphone on the server",
                not after.get("devices") and not after.get("printers"),
                f"devices: {after.get('devices')}; redirected printers: {after.get('printers')}",
            )
        finally:
            p.finish()

    # -- picture
    def picture(self):
        runs = [
            ("avc444", []),
            ("avc420", []),
            ("progressive", []),
            ("rfx", []),
            ("none", []),
            ("avc420", ["--check", "hardware-off"]),
        ]
        for codec, extra in runs:
            label = codec + (" hardware option off" if extra else "")
            t = self.server_time()
            p = self.probe(f"picture-{codec}{'-hw' if extra else ''}", ["--gfx", codec, *extra])
            try:
                if not p.connected():
                    self.res.add(f"V19-{label}", "picture", f"Picture with {label}", False, "no session")
                    continue
                time.sleep(3)
                parts = []
                if self.win:
                    self.win.marker("animate-ready", present=False)
                    self.win.start_task("animate", SESSION_ANIMATE.replace("@SECONDS@", "18"))
                    self.win.wait_marker("animate-ready", 60)
                    for phase in ("gradient (as a video)", "scroll", "window drag"):
                        t0 = time.monotonic()
                        time.sleep(6)
                        v = p.fps_since(t0)
                        parts.append(f"{phase}: {max(v) if v else 0} fps")
                    self.win.task_result("animate", 60)
                s0 = len(p.app("stats"))
                p.send("stats")
                st = p.wait_app("stats", 5, after=s0) or {}
                n = len(p.ev("surfaces"))
                p.send("resize 1280 720")
                surf = p.wait_ev("surfaces", 15, after=n) or {}
                time.sleep(2)
                logons = self.logons_since(t)
                decoder = [a.get("text") for a in p.app("say") if "H.264" in str(a.get("text"))]
                self.res.add(
                    f"V19-{label}",
                    "picture",
                    f"Picture with {label}: frames per second, CPU and memory, and a resize without a new connection",
                    surf.get("width") == 1280 and (logons is None or logons.get("4625") == 0),
                    f"{'; '.join(parts) or 'no in-session load'}; helper "
                    f"CPU {st.get('cpu_s', 0):.1f} s, memory {st.get('mem_mb', 0):.1f} "
                    f"MB; after resize: {surf.get('width')} x {surf.get('height')}; "
                    f"server logons in this session: {logons}{'; ' + str(decoder) if decoder else ''}",
                )
            finally:
                p.finish()

    # -- input
    def keyboard(self):
        if not self.win:
            self.res.add(
                "V20",
                "input",
                "Polish keys and the person's priority in a live session",
                None,
                "not checked: no SSH to the server",
            )
            return
        p = self.probe("input", ["--keyboard-layout", "0x415"])
        try:
            if not p.connected():
                raise RuntimeError("no session")
            time.sleep(3)
            self.win.marker("type-ready", present=False)
            self.win.start_task("type", SESSION_TYPE.replace("@SECONDS@", "14"))
            self.win.wait_marker("type-ready", 60)
            p.send("helper click 400 200")
            time.sleep(0.5)
            p.send("keys-pl")
            time.sleep(1.5)
            p.send("person-vs-agent")
            r = self.win.task_result("type", 60)
            text = base64.b64decode(r.get("text_b64", "")).decode() if r.get("text_b64") else ""
            agent = text[2:]
            self.res.add(
                "V20",
                "input",
                "With the Polish (Programmers) layout, Shift+A and AltGr+A type A and U+0105",
                text.startswith("Aą"),
                f"typed: {text[:2]!r}; session layout {r.get('layout')}; input languages: {r.get('input_languages')}",
            )
            self.res.add(
                "V21",
                "input",
                "The person's key stops the agent's text",
                0 < len(agent.strip()) < len("agent " * 20) and agent.endswith(" "),
                f"agent text that arrived: {len(agent)} characters, "
                f"ends with the person's space: {agent.endswith(' ')}; helper: {(p.ev('agent_stopped') or [{}])[0]}",
            )
        finally:
            p.finish()

    # -- reconnection
    def reconnect(self):
        t = self.server_time()
        p = self.probe("reconnect")
        try:
            if not p.connected():
                raise RuntimeError("no session")
            cookie = p.wait_ev("arc_cookie", 30)
            time.sleep(2)
            before = self.logons_since(t)
            p.send("drop")
            back = p.wait_ev("reconnected", 90)
            time.sleep(5)
            after = self.logons_since(t)
            alive = p.p.poll() is None
            results = [
                f"{e.get('n')}: {'back' if e.get('ok') else e.get('freerdp_error_name')}"
                for e in p.ev("reconnect_result")
            ]
            self.res.add(
                "V22",
                "reconnect",
                "After a dropped link the session comes back on its "
                "own, with the password the app holds and one new sign-in",
                bool(back) and alive and (after is None or after.get("4625") == 0),
                f"ARC cookie: {bool(cookie)}; attempts: {results}; server "
                f"logons before the drop: {before}, after: {after}",
            )
            # A refused login on reconnection: no second attempt.
            t2 = self.server_time()
            tried = len(p.ev("reconnect_attempt"))
            p.send("wrong-password")
            p.wait_app("wrong_password_held", 5)
            p.send("drop")
            ended = p.wait_app("ended", 120) or {}
            time.sleep(10)
            logons = self.logons_since(t2)
            attempts = p.ev("reconnect_attempt")[tried:]
            self.res.add(
                "V23",
                "reconnect",
                "A refused login on reconnection stops at once: one 4625, no second attempt, the app asks the person",
                ended.get("outcome") == "logon_failed"
                and ended.get("needs_person") is True
                and len(attempts) == 1
                and (logons is None or logons.get("4625") == 1),
                f"outcome {ended.get('outcome')}, asks the person: {ended.get('needs_person')}; "
                f"attempts in this session: {len(attempts)}; server "
                f'logons since: {logons}; window: "{ended.get("window")}"',
            )
        finally:
            p.finish()
        if self.cfg.outage == "pf":
            self.outage()
        if self.win:
            self.win.logoff_rdp()

    def outage(self):
        """A silent outage with pf: packets to and from the server are
        dropped for 30 s. Needs root (sudo pfctl)."""
        anchor = "com.apple/250.LeylineP6"
        p = self.probe("outage")
        try:
            if not p.connected():
                raise RuntimeError("no session")
            p.wait_ev("arc_cookie", 30)
            tok = subprocess.run(["sudo", "pfctl", "-E"], capture_output=True, text=True, check=False)
            token = next((x.split(":")[1].strip() for x in tok.stderr.splitlines() if x.startswith("Token")), "")
            host, port = self.cfg.host, self.cfg.port
            rules = (
                f"block drop quick proto tcp from any to {host} port {port}\n"
                f"block drop quick proto tcp from {host} port {port} to any\n"
            )
            subprocess.run(["sudo", "pfctl", "-a", anchor, "-f", "-"], input=rules.encode(), check=False)
            t0 = time.monotonic()
            time.sleep(30)
            subprocess.run(["sudo", "pfctl", "-a", anchor, "-F", "rules"], check=False, capture_output=True)
            if token:
                subprocess.run(["sudo", "pfctl", "-X", token], check=False, capture_output=True)
            restored = time.monotonic()
            back = p.wait_ev("reconnected", 90)
            took = time.monotonic() - restored
            lost = p.ev("connection_lost")
            self.res.add(
                "V24",
                "reconnect",
                "A silent 30 s outage (pf): the session comes back "
                "within 30 s after the link returns, or says that it cannot",
                bool(back) and took <= 30 or bool(p.app("ended")),
                f"lost noticed: {bool(lost)}; back {took:.1f} s after "
                f"the link returned: {bool(back)}; "
                f"attempts: {[e.get('freerdp_error_name') for e in p.ev('reconnect_result')]}; "
                f"outage started {t0:.0f}",
            )
        finally:
            p.finish()

    # -- crashes
    def crashes(self):
        # During a file copy from the server.
        if self.win:
            names = [{"rel": f"many/{i:04d}.txt", "size": 20_000} for i in range(1000)]
            self.win.ps_json(SERVER_TREE.replace("@ROOT@", CRASH_DIR).replace("@NAMES@", b64(json.dumps(names))), 600)
            p = self.probe("crash-copy", ["--check", "clipboard"])
            try:
                if not p.connected():
                    raise RuntimeError("no session")
                p.wait_ev("clip_ready", 15)
                n = len(p.ev("clip_remote_formats"))
                self.win.in_session("clipset-crash", clip_set("files", root=CRASH_DIR), 30)
                p.wait_ev("clip_remote_formats", 10, after=n)
                p.send("paste files")
                p.wait_ev("clip_file_done", 60, after=10)
                p.send("crash")
            finally:
                ended = p.finish()
            self.res.add(
                "V25",
                "crash",
                "The helper crashes during a file copy: the app survives, the window says so, no partial file",
                ended.get("signal") == 6
                and ended.get("partials") == 0
                and not ended.get("folder_left")
                and "Session ended" in ended.get("window", ""),
                f'signal {ended.get("signal")}; window: "{ended.get("window")}"; '
                f".part files: {ended.get('partials')}; helper folder left: {ended.get('folder_left')}",
            )
        # During H.264 decoding.
        p = self.probe("crash-h264", ["--gfx", "avc420"])
        try:
            if not p.connected():
                raise RuntimeError("no session")
            if self.win:
                self.win.marker("animate-ready", present=False)
                self.win.start_task("animate-crash", SESSION_ANIMATE.replace("@SECONDS@", "30"))
                self.win.wait_marker("animate-ready", 60)
            time.sleep(4)
            frames = len(p.ev("frame"))
            p.send("crash")
        finally:
            ended = p.finish()
        self.res.add(
            "V26",
            "crash",
            "The helper crashes during H.264 decoding: the app survives and the window says so",
            ended.get("signal") == 6 and "Session ended" in ended.get("window", "") and not ended.get("folder_left"),
            f'signal {ended.get("signal")}; frames before: {frames}; window: "{ended.get("window")}"',
        )
        if self.win:
            self.win.logoff_rdp()

    def leftovers(self):
        tmp = tempfile.gettempdir()
        left = glob.glob(os.path.join(tmp, "leyline-p6-live.*")) + glob.glob(os.path.join(tmp, "leyline-p6-offer-*"))
        self.res.add(
            "V27",
            "files",
            "Nothing of the run is left in $TMPDIR (helper folders, offered files)",
            not left,
            f"left: {len(left)}",
        )


def write_results(path, res, cfg, started):
    with open(path, encoding="utf-8") as f:
        text = f.read()
    for marker in ("## Live checks of the second slice", "## Live checks"):
        if marker in text:
            text = text[: text.index(marker)].rstrip() + "\n"
            break
    counts = {}
    for r in res.rows:
        counts[r[3]] = counts.get(r[3], 0) + 1
    mac = subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True, check=False).stdout.strip()
    out = [
        "",
        "## Live checks",
        "",
        f"Written by `run.sh live-all` on {started:%Y-%m-%d}, from macOS {mac}, against the lab",
        f"server with its test account. Drop: {cfg.outage}. The server's address, account and",
        "fingerprints are not recorded here. What each check does is in third-slice.md.",
        "",
        ", ".join(f"{n} {k}" for k, n in sorted(counts.items())) + ".",
        "",
        "| Id | Area | Check | Result | What happened |",
        "|---|---|---|---|---|",
    ]
    for rid, area, test, result, detail in res.rows:
        out.append(f"| {rid} | {area} | {test} | {result} | {detail.replace('|', '\\|')} |")
    with open(path, "w", encoding="utf-8") as f:
        f.write(text + "\n".join(out) + "\n")


def main():
    ap = argparse.ArgumentParser(description="Prototype 6: every live check, unattended.")
    ap.add_argument("--app", required=True)
    ap.add_argument("--helper", required=True)
    ap.add_argument("--profile", required=True)
    ap.add_argument("--results", required=True)
    ap.add_argument("--host", required=True)
    ap.add_argument("--port", type=int, default=3389)
    ap.add_argument("--user", required=True)
    ap.add_argument("--fingerprint", required=True)
    ap.add_argument("--ssh", help="ssh target for the test user, e.g. a Host from ~/.ssh/config")
    ap.add_argument(
        "--outage", choices=("shutdown", "pf"), default="shutdown", help="how a link drop is made; pf needs sudo"
    )
    ap.add_argument("--big", action="store_true", help="add a file over 4 GB to the file copy")
    ap.add_argument(
        "--only", default="", help="comma-separated: session,clipboard,switch,picture,input,reconnect,crash"
    )
    ap.add_argument("--no-write", action="store_true", help="do not change results.md")
    cfg = ap.parse_args()
    if os.environ.get("HERDR_ENV") == "1":
        print("Run this outside herdr: it reads the lab's password.", file=sys.stderr)
        return 2
    started = datetime.datetime.now()
    cfg.work = os.path.realpath(tempfile.mkdtemp(prefix="leyline-p6-live-all."))
    if sys.stdin.isatty():
        password = bytearray(getpass.getpass(f"Password for {cfg.user}: ").encode())
    else:
        password = bytearray(sys.stdin.buffer.readline().rstrip(b"\r\n"))
    if not password:
        print("The password is empty.", file=sys.stderr)
        return 2
    res = Results([cfg.host, cfg.user, cfg.fingerprint, cfg.ssh or ""])
    # Closed in the finally block below.
    log = open(os.path.join(cfg.work, "ssh.log"), "w", encoding="utf-8")  # noqa: SIM115
    win = Windows(cfg.ssh, log) if cfg.ssh else None
    run = Run(cfg, password, win, res)
    only = set(filter(None, cfg.only.split(",")))
    steps = [
        ("headless", run.headless),
        ("session", run.session_and_end),
        ("clipboard", run.clipboard),
        ("clipboard", run.pasteboard_text),
        ("switch", run.switch),
        ("picture", run.picture),
        ("input", run.keyboard),
        ("reconnect", run.reconnect),
        ("crash", run.crashes),
        ("leftovers", run.leftovers),
    ]
    try:
        if win:
            win.cleanup()
        for name, step in steps:
            if only and name not in only and name not in ("headless", "leftovers"):
                continue
            print(f"== {name}", flush=True)
            try:
                step()
            except Exception as e:  # noqa: BLE001 - one failed step must not stop the run
                res.add("E", name, f"Step {name} could not finish", False, f"{type(e).__name__}: {e}")
    finally:
        for i in range(len(password)):
            password[i] = 0
        if win:
            try:
                win.logoff_rdp()
                win.cleanup()
            except Exception as e:  # noqa: BLE001
                print(f"cleanup on the server failed: {e}", file=sys.stderr)
        log.close()
    if not cfg.no_write:
        write_results(cfg.results, res, cfg, started)
        print(f"Wrote the Live checks section of {cfg.results}")
    print(f"Logs of this run: {cfg.work} (remove it when done)")
    return 0 if all(r[3] != "FAIL" for r in res.rows) else 1


if __name__ == "__main__":
    sys.exit(main())
