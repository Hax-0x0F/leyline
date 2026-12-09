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
import socket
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

    def has(self, rid):
        return any(r[0] == rid for r in self.rows)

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
# A retried call carries the same nonce: a task that this call already
# registered and started is not started twice.
$nonce = '@NONCE@'
$svc = New-Object -ComObject Schedule.Service
$svc.Connect()
$old = $null
try { $old = $svc.GetFolder('\').GetTask("LeylineP6-$name") } catch { }
if ($old -and $old.Definition.RegistrationInfo.Description -eq $nonce -and $old.LastRunTime.Year -gt 2000) {
  'started before'
  return
}
$ps1 = Join-Path $d "$name.ps1"
$out = Join-Path $d "$name.json"
Remove-Item -Force -ErrorAction SilentlyContinue $out
$text = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('@SCRIPT@'))
[IO.File]::WriteAllText($ps1, $text, (New-Object Text.UTF8Encoding $true))
$arg = "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ps1`" -Out `"$out`" -Dir `"$d`""
# The Task Scheduler's COM API: CIM, which the ScheduledTasks cmdlets use,
# denies a standard user over SSH on Windows Server 2025 (third-slice.md).
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$def = $svc.NewTask(0)
$def.RegistrationInfo.Description = $nonce
$def.Principal.LogonType = 3   # TASK_LOGON_INTERACTIVE_TOKEN
$def.Principal.RunLevel = 0    # TASK_RUNLEVEL_LUA: limited
$def.Settings.DisallowStartIfOnBatteries = $false
$def.Settings.StopIfGoingOnBatteries = $false
$def.Settings.ExecutionTimeLimit = 'PT20M'
$def.Settings.Enabled = $true
$a = $def.Actions.Create(0)    # TASK_ACTION_EXEC
$a.Path = 'powershell.exe'
$a.Arguments = $arg
# 6: create or update; 3: TASK_LOGON_INTERACTIVE_TOKEN, so no password.
$t = $svc.GetFolder('\').RegisterTaskDefinition("LeylineP6-$name", $def, 6, $me, $null, 3)
$t.Run($null) | Out-Null
'started'
"""

TASK_RESULT = r"""
$d = Join-Path $env:LOCALAPPDATA 'LeylineP6'
$out = Join-Path $d '@NAME@.json'
$end = (Get-Date).AddSeconds(@TIMEOUT@)
while (-not (Test-Path $out) -and (Get-Date) -lt $end) { Start-Sleep -Milliseconds 300 }
if (Test-Path $out) { [Convert]::ToBase64String([IO.File]::ReadAllBytes($out)) }
else { [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('{"timeout":true}')) }
# A COM error ignores -ErrorAction: a task that is already gone must not
# add an error after the result.
try {
  $svc = New-Object -ComObject Schedule.Service
  $svc.Connect()
  $svc.GetFolder('\').DeleteTask('LeylineP6-@NAME@', 0)
} catch { }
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

# A clipboard format's bytes as they are, through user32: Windows
# PowerShell 5.1 runs WinForms in its .NET 4.0 compatibility mode, which
# reads and writes "HTML Format" in the ANSI code page instead of UTF-8.
# In the second live run on 2026-12-08, Set-Clipboard -AsHtml turned the
# Polish letters into their closest Latin ones and the HTML into ANSI bytes
# (V7), so the run checks the bytes itself.
RAW_CLIP = r"""
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class LeyClip {
  [DllImport("user32.dll")] static extern bool OpenClipboard(IntPtr owner);
  [DllImport("user32.dll")] static extern bool CloseClipboard();
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern uint RegisterClipboardFormat(string name);
  [DllImport("user32.dll")] static extern IntPtr GetClipboardData(uint format);
  [DllImport("kernel32.dll")] static extern IntPtr GlobalLock(IntPtr h);
  [DllImport("kernel32.dll")] static extern bool GlobalUnlock(IntPtr h);
  [DllImport("kernel32.dll")] static extern UIntPtr GlobalSize(IntPtr h);
  public static byte[] Get(string name) {
    uint f = RegisterClipboardFormat(name);
    bool open = false;
    for (int i = 0; i < 50 && !(open = OpenClipboard(IntPtr.Zero)); i++) System.Threading.Thread.Sleep(100);
    if (!open) return null;
    try {
      IntPtr h = GetClipboardData(f);
      if (h == IntPtr.Zero) return null;
      IntPtr p = GlobalLock(h);
      if (p == IntPtr.Zero) return null;
      try {
        byte[] b = new byte[(int)GlobalSize(h).ToUInt64()];
        Marshal.Copy(p, b, 0, b.Length);
        return b;
      } finally { GlobalUnlock(h); }
    } finally { CloseClipboard(); }
  }
}
'@
function RawB64([string]$name) { $b = [LeyClip]::Get($name); if ($b) { [Convert]::ToBase64String($b) } else { $null } }
"""

# Clipboard: what the session's clipboard holds now. GetText blocks until
# rdpclip fetched the data from the client.
SESSION_CLIP_GET = (
    RAW_CLIP
    + r"""
$c = [System.Windows.Forms.Clipboard]
$r.formats = @($c::GetDataObject().GetFormats())
$r.text = $c::GetText([System.Windows.Forms.TextDataFormat]::UnicodeText)
$r.html_b64 = RawB64 'HTML Format'
$img = $c::GetImage()
if ($img) { $r.image = @{ w = $img.Width; h = $img.Height; p00 = $img.GetPixel(0, 0).ToArgb() } }
"""
)

# HTML goes on as CF_HTML in UTF-8 that the script builds itself, from a
# MemoryStream, which WinForms copies byte for byte; html_b64 is what the
# clipboard then holds.
SESSION_CLIP_SET = (
    RAW_CLIP
    + r"""
$kind = '@KIND@'
if ($kind -eq 'text') { Set-Clipboard -Value (U '@VALUE@') }
elseif ($kind -eq 'html') {
  $frag = [Text.Encoding]::UTF8.GetBytes((U '@VALUE@'))
  $pre = [Text.Encoding]::ASCII.GetBytes("<html><body>`r`n<!--StartFragment-->")
  $post = [Text.Encoding]::ASCII.GetBytes("<!--EndFragment-->`r`n</body></html>")
  $fmt = "Version:0.9`r`nStartHTML:{0:D10}`r`nEndHTML:{1:D10}`r`nStartFragment:{2:D10}`r`nEndFragment:{3:D10}`r`n"
  $hl = ($fmt -f 0, 0, 0, 0).Length
  $sf = $hl + $pre.Length; $ef = $sf + $frag.Length; $eh = $ef + $post.Length
  $head = [Text.Encoding]::ASCII.GetBytes(($fmt -f $hl, $eh, $sf, $ef))
  $bytes = [byte[]]($head + $pre + $frag + $post + @(0))
  $do = New-Object System.Windows.Forms.DataObject
  $do.SetData('HTML Format', (New-Object IO.MemoryStream (, $bytes)))
  [System.Windows.Forms.Clipboard]::SetDataObject($do, $true)
  $r.html_b64 = RawB64 'HTML Format'
}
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
)

# Pastes the clipboard's files into a new folder through the shell, as
# Explorer does, then waits until the expected number of files arrived.
# The formats on the clipboard and the verb found are recorded first, so a
# failure tells the clipboard from the shell. The wait pumps the thread's
# messages: the shell's copy may call back into this STA thread.
SESSION_PASTE_FILES = r"""
$dest = @DEST@
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $dest
New-Item -ItemType Directory -Force $dest | Out-Null
$r.formats = @([System.Windows.Forms.Clipboard]::GetDataObject().GetFormats())
$shell = New-Object -ComObject Shell.Application
$folder = $shell.Namespace($dest).Self
$r.verbs = @($folder.Verbs() | ForEach-Object { $_.Name })
$verb = $folder.Verbs() | Where-Object { ($_.Name -replace '&', '') -eq 'Paste' } | Select-Object -First 1
$t0 = Get-Date
if ($verb) { $verb.DoIt(); $r.paste = 'verb' } else { $folder.InvokeVerb('paste'); $r.paste = 'canonical' }
$want = @WANT@
$end = (Get-Date).AddSeconds(@TIMEOUT@)
$last = -1; $same = 0
while ((Get-Date) -lt $end) {
  for ($i = 0; $i -lt 10; $i++) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 50 }
  $n = @(Get-ChildItem -Recurse -File -Force $dest).Count
  if ($n -ge $want -and $n -eq $last) { $same++ } else { $same = 0 }
  if ($same -ge 4) { break }
  $last = $n
}
$r.files = @(Get-ChildItem -Recurse -File -Force $dest).Count
$r.seconds = ((Get-Date) - $t0).TotalSeconds
"""

# The redirection switch: a file open on the drive and a copy from it,
# running when the app turns redirection off (marker "switched"). The
# devices come first and on their own: in the second live run on
# 2026-12-08 the drive's part failed and took every other value with it.
# Each part records its own error; "drive-running" says whether the copy
# started ("x") or why not.
SESSION_DRIVE = r"""
try {
  $r.devices = @(Get-PnpDevice -PresentOnly -ErrorAction Stop |
    Where-Object { $_.Class -in @('@CLASSES@'.Split(',')) -and
                   ($_.FriendlyName -match 'Remote|Redirected|RDP|TS' -or $_.InstanceId -match 'TS_|RDP|TERMINPUT') } |
    ForEach-Object { "$($_.Class): $($_.FriendlyName)" })
} catch { $r.devices_error = "$_" }
try {
  $r.printers = @(Get-Printer -ErrorAction Stop | Where-Object { $_.Name -match 'redirected' } |
    ForEach-Object { $_.Name })
} catch { $r.printers_error = "$_" }
$root = '\\tsclient\Leyline'
$r.before_exists = Test-Path $root
# cmd redirects net's error output itself: in Windows PowerShell 5.1, 2>&1
# on a native command under $ErrorActionPreference = 'Stop' turns its
# error text into an exception, which ended this task before the drive was
# checked in the third to fifth live runs on 2026-12-08.
$r.tsclient = (cmd /c 'net view \\tsclient 2>&1' | Out-String).Trim()
try {
  $doc = [IO.File]::Open("$root\doc.txt", 'Open', 'Read', 'ReadWrite')
  $buf = New-Object byte[] 65536
  $r.doc_first_read = $doc.Read($buf, 0, 4096)
  $big = [IO.File]::OpenRead("$root\big.bin")
} catch {
  $r.open_error = "$_"
  [IO.File]::WriteAllText((Join-Path $Dir 'drive-running'), "open failed: $_")
  throw
}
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
# A task's process starts in the background, so Windows does not let it
# take the foreground: the run's click on the box does. The task records
# whether the click and the keys reached the box, whether it had the
# foreground, and the input language of its thread: the Polish
# (Programmers) one if installed, selected here, since scan codes mean what
# the receiving thread's layout says. (Get-Culture).KeyboardLayoutId, used
# before, is the regional format's default layout, not the active one. The
# text is read before the form closes, while the box still exists.
SESSION_TYPE = r"""
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class LeyFg {
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
}
'@
$f = New-Object System.Windows.Forms.Form
$f.StartPosition = 'Manual'; $f.Location = New-Object System.Drawing.Point 100, 100
$f.Size = New-Object System.Drawing.Size 640, 240; $f.TopMost = $true; $f.Text = 'Leyline P6 input'
$box = New-Object System.Windows.Forms.TextBox
$box.Multiline = $true; $box.Dock = 'Fill'; $box.Font = New-Object System.Drawing.Font 'Consolas', 14
$f.Controls.Add($box)
$script:keys = 0; $script:clicks = 0; $script:typed = ''
$box.Add_KeyDown({ $script:keys++ })
$box.Add_MouseDown({ $script:clicks++ })
$pl = @([System.Windows.Forms.InputLanguage]::InstalledInputLanguages |
  Where-Object { $_.Culture.Name -eq 'pl-PL' -and $_.LayoutName -match 'Program' }) | Select-Object -First 1
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = @SECONDS@ * 1000
$timer.Add_Tick({
  $timer.Stop()
  $script:typed = $box.Text
  $r.foreground_at_end = ([LeyFg]::GetForegroundWindow() -eq $f.Handle)
  $r.focused_at_end = $box.Focused
  $f.Close()
})
$f.Add_Shown({
  $f.Activate(); $box.Focus()
  if ($pl) { [System.Windows.Forms.InputLanguage]::CurrentInputLanguage = $pl }
  $r.foreground_at_start = ([LeyFg]::GetForegroundWindow() -eq $f.Handle)
  $b = $box.RectangleToScreen($box.ClientRectangle)
  $r.box_on_screen = "$($b.X),$($b.Y) $($b.Width)x$($b.Height)"
  [IO.File]::WriteAllText((Join-Path $Dir 'type-ready'), 'x'); $timer.Start()
})
[System.Windows.Forms.Application]::Run($f)
$r.text_b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($script:typed))
$r.keys = $script:keys; $r.clicks = $script:clicks
$cur = [System.Windows.Forms.InputLanguage]::CurrentInputLanguage
$r.layout = '{0} {1} 0x{2:X8}' -f $cur.Culture.Name, $cur.LayoutName, $cur.Handle.ToInt64()
$r.polish_programmers_installed = [bool]$pl
$screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$r.screen = "$($screen.Width)x$($screen.Height)"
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
$me = U '@USER@'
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

    def __init__(self, target, log, who="user"):
        self.target = target
        self.log = log
        # "user" or "gateway", for ssh.log; never the target itself.
        self.who = who

    def ps(self, script, timeout=120, what=None, retries=0):
        """Runs script; `what` names the call in ssh.log and in errors.
        A call that does not end in `timeout` is tried again up to
        `retries` times: only reads, and writes that are the same when
        repeated, pass retries."""
        for attempt in range(retries + 1):
            try:
                return self._ps(script, timeout, what, last=attempt == retries)
            except TimeoutError:
                self.log.write(f"--- ssh {self.who}: trying again ({attempt + 1} of {retries})\n")
                self.log.flush()
        raise AssertionError("unreachable")

    def _ps(self, script, timeout, what, last):
        enc = base64.b64encode(BOOT.encode("utf-16-le")).decode()
        cmd = [
            "ssh",
            "-o",
            "BatchMode=yes",
            "-o",
            "ConnectTimeout=15",
            "-o",
            "ServerAliveInterval=15",
            self.target,
            f"powershell -NoProfile -NonInteractive -EncodedCommand {enc}",
        ]
        what = what or next((x.strip() for x in script.splitlines() if x.strip()), "")[:70]
        t0 = time.monotonic()
        stamp = datetime.datetime.now().strftime("%H:%M:%S")
        try:
            p = subprocess.run(cmd, input=script.encode("ascii"), capture_output=True, timeout=timeout, check=False)
        except subprocess.TimeoutExpired as e:
            self.log.write(f"--- ssh {self.who} {stamp} {what!r}: TIMEOUT after {timeout} s\n")
            self.log.write(f"{(e.stderr or b'').decode(errors='replace')}\n")
            self.log.flush()
            if not last:
                raise TimeoutError(what) from None
            raise RuntimeError(f"PowerShell over SSH ({self.who}) did not finish in {timeout} s: {what}") from None
        took = time.monotonic() - t0
        self.log.write(
            f"--- ssh {self.who} {stamp} {what!r} rc={p.returncode} {took:.1f} s\n{p.stderr.decode(errors='replace')}\n"
        )
        self.log.flush()
        if p.returncode != 0:
            raise RuntimeError(
                f"PowerShell over SSH failed ({p.returncode}): {p.stderr.decode(errors='replace')[-400:]}"
            )
        return p.stdout.decode(errors="replace").strip()

    def ps_json(self, body, timeout=120, retries=0):
        """Runs body, which sets $r, and returns $r."""
        script = (
            "$ErrorActionPreference = 'Stop'\n"
            "function U([string]$s) { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($s)) }\n"
            "$r = $null\n" + body + "\n$j = ConvertTo-Json -InputObject $r -Depth 6 -Compress\n"
            "[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($j))\n"
        )
        out = self.ps(script, timeout, retries=retries).splitlines()
        return json.loads(base64.b64decode(out[-1]).decode("utf-8-sig")) if out else None

    def start_task(self, name, body):
        """Registers and starts a task; a call that hangs is tried again with
        the same nonce, which never starts the task twice."""
        script = TASK_HEAD + body + TASK_TAIL
        s = (
            START_TASK.replace("@NAME@", name)
            .replace("@NONCE@", os.urandom(8).hex())
            .replace("@SCRIPT@", base64.b64encode(script.encode()).decode())
        )
        return self.ps(s, 60, what=f"start task {name}", retries=2)

    def task_result(self, name, timeout):
        s = TASK_RESULT.replace("@NAME@", name).replace("@TIMEOUT@", str(int(timeout)))
        out = self.ps(s, timeout + 60, what=f"result of task {name}", retries=1).splitlines()
        return json.loads(base64.b64decode(out[-1]).decode("utf-8-sig")) if out else {"timeout": True}

    def in_session(self, name, body, timeout=60):
        self.start_task(name, body)
        return self.task_result(name, timeout)

    def marker(self, name, present=True):
        verb = "New-Item -Force -ItemType File" if present else "Remove-Item -Force -ErrorAction SilentlyContinue"
        self.ps(
            "$d = Join-Path $env:LOCALAPPDATA 'LeylineP6'; New-Item -ItemType Directory -Force $d | Out-Null; "
            f"{verb} (Join-Path $d '{name}') | Out-Null",
            30,
            retries=2,
        )

    def wait_marker(self, name, timeout):
        s = (
            f"$p = Join-Path (Join-Path $env:LOCALAPPDATA 'LeylineP6') '{name}'; "
            f"$end = (Get-Date).AddSeconds({int(timeout)}); "
            "while (-not (Test-Path $p) -and (Get-Date) -lt $end) { Start-Sleep -Milliseconds 200 }; Test-Path $p"
        )
        return self.ps(s, timeout + 60).splitlines()[-1].strip() == "True"

    # The administrator's target on the same machine, when the run has one
    # (--gateway-ssh to the lab's single VM): reads that do not need the
    # test user go there, so they never race the test user's own logons.
    admin = None
    # The test user's account name, for reads made as the administrator.
    account = ""

    def reader(self):
        return self.admin or self

    def now(self):
        r = self.reader()
        return r.ps("(Get-Date).ToUniversalTime().ToString('o')", 30, retries=3).splitlines()[-1].strip()

    def logons(self, since):
        body = LOGONS.replace("@SINCE@", b64(since)).replace("@USER@", b64(self.account))
        return self.reader().ps_json(body, 60, retries=2) or []

    def sessions(self):
        who = self.account.replace("'", "")
        return self.reader().ps(
            f"quser 2>&1 | Where-Object {{ $_ -match 'USERNAME' -or $_ -match '\\b{who}\\b' }} | Out-String",
            30,
            retries=3,
        )

    # An SSH logon of the test user while its RDP logon runs can hang: in
    # the third live run on 2026-12-08, sshd accepted one 0.4 s after the
    # Local Session Manager's "Shell start notification" (event 22) and it
    # never ended. So once a session connects, the run waits for event 22
    # (a new logon) or 25 (a reconnection) of the user, read as the
    # administrator, then `after_logon` seconds more; without an
    # administrator's target it waits `logon_quiet` seconds.
    after_logon = 10
    logon_quiet = 20

    def wait_logon(self, started):
        """After a session that began at monotonic time `started`
        connected; returns what it saw."""
        if not self.admin:
            time.sleep(self.logon_quiet)
            return f"waited {self.logon_quiet} s (no administrator's target)"
        head = f"$who = U '{b64(self.account)}'; "
        body = (
            "$r = @(Get-WinEvent -FilterHashtable @{ LogName = "
            "'Microsoft-Windows-TerminalServices-LocalSessionManager/Operational'; Id = 22, 25; "
            "StartTime = $since } -ErrorAction SilentlyContinue | "
            "Where-Object { $_.Message -match ('\\\\' + [regex]::Escape($who) + '\\b') } | ForEach-Object { $_.Id })"
        )
        end = time.monotonic() + 60
        seen = []
        while time.monotonic() < end:
            # The window grows with the wait; 5 s more for clock skew.
            ago = int(time.monotonic() - started) + 5
            seen = self.admin.ps_json(f"$since = (Get-Date).AddSeconds(-{ago}); " + head + body, 30, retries=2) or []
            if seen:
                break
            time.sleep(2)
        time.sleep(self.after_logon)
        return f"logon events {seen}, then {self.after_logon} s"

    # The first SSH logon of the test user right after its RDP session
    # signed out can hang: in the second live run on 2026-12-08, sshd
    # accepted it 0.2 s after "Session logoff succeeded" and it never ended.
    # In the third run one hung 0.4 s after a new RDP logon's shell start
    # (wait_logon). So after a sign-out the run waits `quiet` seconds with
    # no SSH and no RDP logon, then makes one short, repeatable call, and
    # every step starts with one too
    # (docs/findings/rdp.md#an-ssh-logon-during-an-rdp-logon-of-the-same-user-can-hang).
    settle_timeout = 20
    settle_retries = 4
    quiet = 15

    def settle(self):
        """One short, repeatable SSH call after a sign-out."""
        return self.ps(
            "'ready'", self.settle_timeout, what="first logon after the sign-out", retries=self.settle_retries
        )

    def logoff_rdp(self):
        """Signs out the user's RDP sessions (not the SSH one). logoff.exe
        waits for the session to end; each one gets 30 s, so a session
        that does not end cannot hold the SSH call until its timeout. A
        sign-out is followed by settle()."""
        out = self.ps(
            "quser 2>$null | Select-Object -Skip 1 | ForEach-Object { $c = ($_.Trim() -split '\\s+'); "
            "$id = $c | Where-Object { $_ -match '^\\d+$' } | Select-Object -First 1; "
            "if ($id) { $p = Start-Process logoff.exe -ArgumentList $id -NoNewWindow -PassThru; "
            'if ($p.WaitForExit(30000)) { "logged off $id" } '
            'else { $p.Kill(); "logoff $id did not end in 30 s: $(quser 2>&1 | Out-String)" } } }',
            what="logoff the RDP sessions",
        )
        self.log.write(f"--- logoff: {out.strip() or 'no session'}\n")
        if "logged off" in out or "did not end" in out:
            self.wait_signed_out()
            time.sleep(self.quiet)
            self.settle()
        return out

    signed_out_timeout = 90

    def wait_signed_out(self):
        """Until quser lists no session of the test user, read as the
        administrator when the run has that target. A new logon while the
        last session still ends was reconnected into it and dropped (switch
        step, 2026-12-08), or ended by the server at once (profile step,
        2026-12-09). Returns whether the sessions were gone in time."""
        who = self.account.lower()
        end = time.monotonic() + self.signed_out_timeout
        while True:
            rows = [x for x in self.sessions().splitlines() if x.strip() and "USERNAME" not in x]
            left = [x for x in rows if who and who in x.lower()]
            if not left:
                return True
            if time.monotonic() > end:
                self.log.write(f"--- sessions still there after {self.signed_out_timeout} s: {left}\n")
                return False
            time.sleep(2)

    def cleanup(self):
        self.ps(
            "try { $svc = New-Object -ComObject Schedule.Service; $svc.Connect(); $f = $svc.GetFolder('\\'); "
            "@($f.GetTasks(1)) | Where-Object { $_.Name -like 'LeylineP6-*' } | "
            "ForEach-Object { try { $f.DeleteTask($_.Name, 0) } catch { } } } catch { }; "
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

    # A new session waits this long after the last one ended. In the third
    # live run on 2026-12-08 the switch step connected 0.2 s after the
    # clipboard step's session ended, and Windows dropped the new
    # connection 0.85 s after it was up, while it still disconnected the
    # old one.
    gap = 5.0
    last_end = 0.0

    def __init__(self, cfg, password, name, extra=(), store="memory", gateway=None, passwords=None):
        """gateway: None, or a dict with transport and optionally
        fingerprint (another one, for the mismatch check). passwords: the
        lines to write first; by default the session's password, then the
        gateway's own when the run has one."""
        self.name = name
        self.lines = []
        # Wall-clock times of the helper's frames, for the link profiles.
        self.frames = []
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
        if gateway:
            argv += [
                "--gateway",
                cfg.gateway,
                "--gateway-port",
                str(cfg.gateway_port),
                "--gateway-transport",
                gateway["transport"],
            ]
            fp = gateway.get("fingerprint", cfg.gateway_fingerprint)
            argv += ["--gateway-fingerprint", fp] if fp else []
            argv += ["--gateway-user", cfg.gateway_user] if cfg.gateway_user else []
        wait = Probe.last_end + Probe.gap - time.monotonic()
        if wait > 0:
            time.sleep(wait)
        # Live as long as the process; finish() closes them. The events
        # file keeps every EVENT and APP line with the run's clock, so a
        # failed check can be read afterwards.
        self.stderr = open(os.path.join(cfg.work, f"probe-{name}.log"), "wb")  # noqa: SIM115
        self.events = open(os.path.join(cfg.work, f"probe-{name}.events"), "w", encoding="utf-8")  # noqa: SIM115
        self.t0 = time.monotonic()
        self.p = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.stderr)
        # The password from the bytearray itself, so Python makes no copy.
        if passwords is None:
            passwords = [password]
            if gateway and cfg.gateway_user:
                passwords.append(cfg.gateway_password)
        for pw in passwords:
            self.p.stdin.write(memoryview(pw))
            self.p.stdin.write(b"\n")
        self.p.stdin.flush()
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for raw in self.p.stdout:
            line = raw.decode(errors="replace").rstrip("\n")
            # Frames are many and say little; the rest goes to the file. A
            # line after finish() closed it is dropped (ValueError).
            if '"event":"frame"' not in line:
                with contextlib.suppress(ValueError):
                    self.events.write(f"{time.monotonic() - self.t0:9.3f} {line}\n")
                    self.events.flush()
            kind, _, rest = line.partition(" ")
            if kind not in ("EVENT", "APP"):
                continue
            try:
                obj = json.loads(rest)
            except ValueError:
                continue
            with self.lock:
                self.lines.append((time.monotonic(), kind, obj))
                if kind == "EVENT" and obj.get("event") == "frame":
                    self.frames.append(time.time())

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

    # Called once, after the first connection: Run waits there for the
    # server's logon to finish before any SSH call as the test user.
    on_connected = None

    def connected(self, timeout=60):
        ok = self.wait(lambda: self.ev("connected") or self.ev("ended"), timeout) and bool(self.ev("connected"))
        if ok and self.on_connected:
            hook, self.on_connected = self.on_connected, None
            hook(self)
        return ok

    def fps_since(self, t0):
        with self.lock:
            v = [o["fps"] for t, k, o in self.lines if k == "APP" and o.get("what") == "fps" and t >= t0]
        return v

    def frames_after(self, t):
        with self.lock:
            return [f for f in self.frames if f > t]

    def gone(self):
        """The session has ended: no frame will come any more."""
        return self.p.poll() is not None or bool(self.ev("ended"))

    def next_frame(self, t, timeout):
        """The first frame after wall-clock time t, or None, at once when
        the session has ended."""
        end = time.time() + timeout
        while time.time() < end:
            f = self.frames_after(t)
            if f:
                return f[0]
            if self.gone():
                return None
            time.sleep(0.01)
        return None

    def settled(self, after, quiet=2.0, timeout=60):
        """The last frame of the burst that follows `after`, once no frame
        came for `quiet` seconds; None if it never settled."""
        end = time.time() + timeout
        while time.time() < end:
            f = self.frames_after(after)
            last = f[-1] if f else None
            if last and time.time() - last >= quiet:
                return last
            if self.gone():
                return last
            time.sleep(0.1)
        return None

    def bytes(self):
        n = len(self.app("bytes"))
        self.send("bytes")
        b = self.wait_app("bytes", 10, after=n) or {}
        return b.get("tx", 0) + b.get("rx", 0)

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
        self.events.close()
        Probe.last_end = time.monotonic()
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


def cf_html(b64text):
    """The fragment of CF_HTML bytes in Base64, and whether they are UTF-8."""
    raw = base64.b64decode(b64text or "").split(b"\0")[0]
    try:
        text, utf8 = raw.decode("utf-8"), True
    except UnicodeDecodeError:
        text, utf8 = raw.decode("utf-8", errors="replace"), False
    a, b = text.find("<!--StartFragment-->"), text.find("<!--EndFragment-->")
    frag = text[a + len("<!--StartFragment-->") : b] if a >= 0 and b > a else ""
    return frag, utf8, len(raw)


def removed_drive_verdict(alive, refused, requests):
    """V17: PASS needs at least one request for the removed drive; without
    one, R9 was not exercised and the row is INFO (None)."""
    if not (alive and refused):
        return False
    return True if requests else None


def no_devices_verdict(after):
    """V18: passes only when the task read both lists and both are empty;
    a task that gave no lists fails, it does not pass."""
    devices, printers = after.get("devices"), after.get("printers")
    return isinstance(devices, list) and isinstance(printers, list) and not devices and not printers


def rdpdr_summary(lines):
    """What rdpdr's log says: FreeRDP announces a drive only after the
    server's User Logged On (rdpdr_main.c, device_announce)."""
    if not lines:
        return "no rdpdr lines in FreeRDP's log"
    return (
        f"server announces: {sum('server announces version' in x for x in lines)}; "
        f"state transitions: {sum('transition from' in x for x in lines)}; "
        f"lines naming USER_LOGGEDON: {sum('USER_LOGGEDON' in x for x in lines)}; "
        f"drives registered with the server: {sum('registered' in x and 'Leyline' in x for x in lines)}; "
        f"ignored or refused packets: {sum('ignoring' in x or 'aborting' in x for x in lines)}; "
        f"{len(lines)} rdpdr or rdpsnd lines in the probe's events file"
    )


def clip_trace(p):
    """What the helper's clipboard did, from its events: the server's
    requests by format, the offers, and every refusal or error."""
    req = {}
    for e in p.ev("clip_request"):
        req[e.get("format")] = req.get(e.get("format"), 0) + 1
    return {
        "ready": len(p.ev("clip_ready")),
        "offers": [(e.get("formats"), e.get("deferred")) for e in p.ev("clip_offered")],
        "server_requests": req,
        "files_opened_for_server": sum(1 for e in p.ev("clip_file_needed") if e.get("mode") == "read"),
        "refused": [e.get("what") for e in p.ev("clip_refused")],
        "errors": [e.get("what") for e in p.ev("error")][:5],
    }


def compare(a, b):
    a = {nfc(k): v for k, v in a.items()}
    b = {nfc(k): v for k, v in b.items()}
    same = sum(1 for k in a if b.get(k) == a[k])
    return same, len(a), sorted(set(a) ^ set(b))[:5]


# ---- RD Gateway and the link profiles (fourth-slice.md) ------------------------

# The gateway's own logs since a time: the logons of its account in the
# Security log, and every event of RD Gateway's operational log, by id.
# Messages stay in the ssh log: they name the client's address.
GW_EVENTS = r"""
$since = [DateTime]::Parse((U '@SINCE@'), $null, 'RoundtripKind')
$user = U '@USER@'
$r = @{}
$f = @{ LogName = 'Security'; Id = 4624, 4625; StartTime = $since }
$r.security = @(Get-WinEvent -FilterHashtable $f `
  -ErrorAction SilentlyContinue | ForEach-Object {
    $x = [xml]$_.ToXml(); $d = @{}
    foreach ($n in $x.Event.EventData.Data) { $d[$n.Name] = $n.'#text' }
    if ($d.TargetUserName -eq $user) {
      @{ id = $_.Id; type = [int]$d.LogonType; package = "$($d.AuthenticationPackageName)" }
    }
  })
$r.gateway = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-TerminalServices-Gateway/Operational';
  StartTime = $since } -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
"""

# When the gateway and the server are one machine: one read of the Security
# log for the session's and the gateway's accounts, so that no event is
# counted for both sides. No matching event is an empty list; any other
# error, such as a denied read, fails the script.
SHARED_EVENTS = r"""
$since = [DateTime]::Parse((U '@SINCE@'), $null, 'RoundtripKind')
$users = @((U '@USERS@') -split "`n")
$r = @{}
try {
  $f = @{ LogName = 'Security'; Id = 4624, 4625; StartTime = $since }
  $ev = @(Get-WinEvent -FilterHashtable $f -ErrorAction Stop)
} catch {
  if ("$($_.FullyQualifiedErrorId)" -notlike 'NoMatchingEventsFound*') { throw }
  $ev = @()
}
$r.security = @($ev | ForEach-Object {
    $x = [xml]$_.ToXml(); $d = @{}
    foreach ($n in $x.Event.EventData.Data) { $d[$n.Name] = $n.'#text' }
    if ($users -contains $d.TargetUserName) {
      @{ id = $_.Id; type = [int]$d.LogonType; process = "$($d.LogonProcessName)".Trim() }
    }
  })
$r.gateway = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-TerminalServices-Gateway/Operational';
  StartTime = $since } -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
"""

# A window to measure in, 1280 x 720 at 0,0: a target that changes colour
# when clicked (and records where), a line that echoes typed keys, a line
# whose text changes on marker text-N (with the server's time), and a page
# that scrolls while marker 'scroll' exists. Marker 'stop' ends it.
SESSION_MEASURE = r"""
$f = New-Object System.Windows.Forms.Form
$f.FormBorderStyle = 'None'; $f.StartPosition = 'Manual'; $f.TopMost = $true; $f.KeyPreview = $true
$f.Location = New-Object System.Drawing.Point 0, 0
$f.Size = New-Object System.Drawing.Size 1280, 720
$f.BackColor = [System.Drawing.Color]::White
function L($x, $y, $w, $h, $size) {
  $l = New-Object System.Windows.Forms.Label
  $l.Location = New-Object System.Drawing.Point $x, $y; $l.Size = New-Object System.Drawing.Size $w, $h
  $l.Font = New-Object System.Drawing.Font 'Segoe UI', $size; $f.Controls.Add($l); $l
}
$target = New-Object System.Windows.Forms.Panel
$target.Location = New-Object System.Drawing.Point 40, 40; $target.Size = New-Object System.Drawing.Size 240, 240
$target.BackColor = [System.Drawing.Color]::SteelBlue; $f.Controls.Add($target)
$echo = L 320 40 920 70 28
$change = L 320 130 920 70 28; $change.Text = 'Text 0'
$page = L 40 320 1200 380 14
$lines = 1..4000 | ForEach-Object { "Line $_ of a long page to scroll through, with a few words to read." }
$page.Text = ($lines[0..14] -join "`r`n")
$script:clicks = New-Object System.Collections.ArrayList
$script:typed = ''
$script:changes = @{}
$script:offset = 0
$script:scrolling = $false
$target.Add_MouseDown({ param($s, $e)
  $p = $target.PointToScreen($e.Location); [void]$script:clicks.Add(@($p.X, $p.Y))
  if ($target.BackColor.Name -eq 'SteelBlue') { $target.BackColor = [System.Drawing.Color]::DarkOrange }
  else { $target.BackColor = [System.Drawing.Color]::SteelBlue }
})
$f.Add_KeyPress({ param($s, $e)
  $script:typed += $e.KeyChar
  $echo.Text = $script:typed.Substring([Math]::Max(0, $script:typed.Length - 40)); $e.Handled = $true
})
$fast = New-Object System.Windows.Forms.Timer
$fast.Interval = 16
$fast.Add_Tick({ if ($script:scrolling) {
  $script:offset = ($script:offset + 1) % 3900
  $page.Text = ($lines[$script:offset..($script:offset + 14)] -join "`r`n") } })
$slow = New-Object System.Windows.Forms.Timer
$slow.Interval = 100
$slow.Add_Tick({
  if (Marker 'stop') { $slow.Stop(); $fast.Stop(); $f.Close(); return }
  $script:scrolling = Marker 'scroll'
  foreach ($n in 1..20) {
    if (-not $script:changes.ContainsKey("$n") -and (Marker "text-$n")) {
      $change.Text = "Changed text number $n, which you can read now"; $change.Refresh()
      $script:changes["$n"] = (Get-Date).ToUniversalTime().ToString('o')
    }
  }
})
$f.Add_Shown({
  $f.Activate(); [IO.File]::WriteAllText((Join-Path $Dir 'measure-ready'), 'x'); $fast.Start(); $slow.Start()
})
[System.Windows.Forms.Application]::Run($f)
$r.clicks = @($script:clicks)
$r.typed = $script:typed
$r.changes = $script:changes
"""

CLEAR_MARKERS = (
    "$d = Join-Path $env:LOCALAPPDATA 'LeylineP6'; "
    "Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $d 'measure-ready'), (Join-Path $d 'scroll'), "
    "(Join-Path $d 'stop'); Get-ChildItem -ErrorAction SilentlyContinue (Join-Path $d 'text-*') | Remove-Item -Force"
)

# Round trip to the gateway (ms) that each profile gives, as TCP connect
# times: the lab's link, then the profile's round trip, its jitter and some
# queueing. An outage gives none.
BANDS = {"none": (0, 60), "poor": (100, 330), "bad": (330, 700), "minimum": (700, 1600)}

# The pass criteria of 2026-12-08 (docs/prototypes/6-to-11.md): key to echo
# median and 95th percentile (ms), and frames per second while scrolling.
CRITERIA = {"none": (50, 100, 30), "poor": (250, 500, 15), "bad": (700, 1500, 5), "minimum": (1500, 3000, 1)}

KEYS = [(0x1E, "a"), (0x30, "b"), (0x2E, "c"), (0x20, "d"), (0x12, "e"), (0x21, "f"), (0x22, "g"), (0x23, "h")]


def local_address(host, port):
    """The Mac's address towards the gateway (no packet is sent)."""
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as u:
            u.connect((host, port))
            return u.getsockname()[0]
    except OSError:
        return ""


def rtt(host, port, timeout=3.0):
    """The median of three TCP connect times to host:port in ms, or None."""
    out = []
    for _ in range(3):
        t = time.monotonic()
        try:
            with socket.create_connection((host, port), timeout=timeout):
                out.append((time.monotonic() - t) * 1000)
        except OSError:
            pass
    return sorted(out)[len(out) // 2] if out else None


def band(ms):
    if ms is None:
        return "outage"
    for name, (lo, hi) in BANDS.items():
        if lo <= ms < hi:
            return name
    return "between"


# The order in which netem.sh schedule applies the profiles.
SCHEDULE = ("none", "poor", "bad", "minimum")


def vm_address(gateway):
    """The gateway VM's IPv4 address, for netem.sh --vm."""
    try:
        return socket.gethostbyname(gateway)
    except OSError:
        return "<the VM's address>"


def netem_command(name, client, vm):
    """The command the person runs on the KVM host for profile `name`:
    netem.sh shapes TCP between both addresses only (lab/netem.sh)."""
    cmd = "outage" if name == "outage" else f"apply {name}"
    return f"sudo ./netem.sh {cmd} --client {client} --vm {vm}"


def passed(name, seen):
    """Whether band `seen` comes after profile `name` in the schedule."""
    return name in SCHEDULE and seen in SCHEDULE and SCHEDULE.index(seen) > SCHEDULE.index(name)


def pct(values, q):
    v = sorted(values)
    return v[min(len(v) - 1, int(q * len(v)))] if v else None


def session_ids(quser):
    """The session ids in quser's output (its first number on each line)."""
    ids = []
    for line in quser.splitlines()[1:]:
        nums = [c for c in line.split() if c.isdigit()]
        if nums:
            ids.append(nums[0])
    return sorted(ids)


def parse_time(iso):
    """PowerShell's round-trip time, with seven digits of fraction."""
    head, _, frac = iso.rstrip("Z").partition(".")
    frac = (frac.split("+")[0].split("-")[0] + "000000")[:6]
    return datetime.datetime.fromisoformat(f"{head}.{frac}+00:00").timestamp()


def account(user):
    """The account name without a domain."""
    return user.split("\\")[-1].split("@")[0]


def addresses(host):
    """The addresses a name resolves to, or an empty set."""
    try:
        return {a[4][0] for a in socket.getaddrinfo(host, None)}
    except (OSError, UnicodeError):
        return set()


def shared_logons(events, gateway_ids=()):
    """One Security log read once for the gateway and the server: the RDP
    sign-ins counted as rdp_logons counts the server's, so the run's own
    SSH logons stay out, and RD Gateway's own events by id."""
    out = rdp_logons(events)
    ids = {}
    for i in gateway_ids or []:
        ids[str(i)] = ids.get(str(i), 0) + 1
    out["gateway_events"] = dict(sorted(ids.items()))
    out["shared"] = True
    return out


class GatewayChecks:
    """Run's steps for RD Gateway and the link profiles."""

    def gw_since(self):
        g = self.gwin
        return g.now() if g else None

    def gw_counts(self, since):
        """The gateway account's logons and RD Gateway's events since."""
        if not self.gwin or not since:
            return None
        user = (self.cfg.gateway_user or self.cfg.user).split("\\")[-1].split("@")[0]
        try:
            r = self.gwin.ps_json(GW_EVENTS.replace("@SINCE@", b64(since)).replace("@USER@", b64(user))) or {}
        except RuntimeError as e:
            return {"error": str(e)[-200:]}
        sec = r.get("security") or []
        ids = {}
        for i in r.get("gateway") or []:
            ids[str(i)] = ids.get(str(i), 0) + 1
        return {
            "4624": sum(1 for e in sec if e.get("id") == 4624),
            "4625": sum(1 for e in sec if e.get("id") == 4625),
            "gateway_events": dict(sorted(ids.items())),
        }

    def shared_log(self):
        """Why the gateway and the server share one Security log, or ''.
        Asked once, before the checks, so its SSH logons fall outside them."""
        if hasattr(self, "_shared"):
            return self._shared
        cfg, why = self.cfg, ""
        if cfg.gateway:
            if cfg.gateway.lower().rstrip(".") == cfg.host.lower().rstrip("."):
                why = "the same host"
            elif addresses(cfg.gateway) & addresses(cfg.host):
                why = "the same address"
            elif self.win and self.gwin:
                try:
                    a, b = (w.ps("$env:COMPUTERNAME").splitlines()[-1].strip().lower() for w in (self.win, self.gwin))
                    why = "the same computer name" if a and a == b else ""
                except (RuntimeError, IndexError):
                    why = ""
        self._shared = why
        return why

    def counts(self, t, g):
        """The logons since t at the server and since g at the gateway, as
        (gateway, server). On a shared Security log, one count of both
        accounts as the gateway's, and None for the server."""
        if not self.shared_log():
            return self.gw_counts(g), self.logons_since(t)
        reader, since = (self.gwin, g) if self.gwin else (self.win, t)
        if not reader or not since:
            return None, None
        users = list(dict.fromkeys(account(u) for u in (self.cfg.user, self.cfg.gateway_user or self.cfg.user)))
        try:
            r = reader.ps_json(SHARED_EVENTS.replace("@SINCE@", b64(since)).replace("@USERS@", b64("\n".join(users))))
        except RuntimeError as e:
            return {"error": str(e)[-200:], "shared": True}, None
        r = r or {}
        return shared_logons(r.get("security"), r.get("gateway")), None

    def logs_text(self, gw, srv):
        """The detail's part on logons."""
        if gw and gw.get("shared"):
            shown = {k: v for k, v in gw.items() if k != "shared"}
            return (
                f"the gateway and the server share one Security log ({self.shared_log()}), "
                f"each event counted once: {shown}"
            )
        return f"gateway: {gw}; server: {srv}"

    def gateway(self):
        cfg = self.cfg
        if not cfg.gateway:
            self.res.add("G0", "gateway", "RD Gateway", None, "not checked: no --gateway")
            return
        self.shared_log()
        expect = {"websocket": 1, "http": 2, "rpc": 3}
        for transport in [t for t in cfg.transports.split(",") if t]:
            # In the second live run on 2026-12-08, an SSH call after
            # G1-websocket did not finish in 120 s and the exception ended
            # the whole step: G1-rpc and G2 to G5 never ran. Each part now
            # fails on its own.
            try:
                self.gateway_transport(transport, expect)
            except Exception as e:  # noqa: BLE001 - the other transports still run
                rid = "E" if self.res.has(f"G1-{transport}") else f"G1-{transport}"
                self.res.add(
                    rid,
                    "gateway",
                    f"A session through RD Gateway over {transport}, or the step after it",
                    False,
                    f"{type(e).__name__}: {e}",
                )
        transport = next((t for t in cfg.transports.split(",") if t), "http")
        for check in (self.gateway_refusals, self.gateway_reconnect):
            try:
                check(transport)
            except Exception as e:  # noqa: BLE001
                self.res.add(
                    "G-" + check.__name__.split("_")[-1],
                    "gateway",
                    "RD Gateway check could not finish",
                    False,
                    f"{type(e).__name__}: {e}",
                )

    def gateway_transport(self, transport, expect):
        t, g = self.server_time(), self.gw_since()
        p = self.probe(f"gw-{transport}", gateway={"transport": transport})
        try:
            ok = p.connected(90)
            first = p.wait_app("first_frame", 30) or {}
            time.sleep(5)
            sockets = (p.ev("connected") or [{}])[0].get("sockets_from_app")
        finally:
            ended = p.finish()
        time.sleep(3)
        gw, srv = self.counts(t, g)
        if gw and gw.get("shared"):
            logs = (
                f"{self.logs_text(gw, srv)} (FreeRDP's source suggests {expect.get(transport)} NTLM "
                "logons at the gateway)"
            )
        else:
            logs = (
                f"gateway logons of its account: {gw} (FreeRDP's source suggests {expect.get(transport)} NTLM "
                f"logons); server logons: {srv}"
            )
        self.res.add(
            f"G1-{transport}",
            "gateway",
            f"A session through RD Gateway over {transport}: logins at the gateway and at the server, no refusal",
            ok
            and (gw is None or (gw.get("4625") == 0 and gw.get("4624", 0) >= 1))
            and (srv is None or (srv.get("4625") == 0 and srv.get("4624", 0) >= 1)),
            f"connected: {ok}; first frame after {first.get('ms', '-')} ms; sockets the app opened on request: "
            f"{sockets}; outcome {ended.get('outcome')}; {logs}",
        )
        if self.win:
            self.win.logoff_rdp()

    def gateway_refusals(self, transport):
        cfg = self.cfg
        # A gateway that does not match its confirmed identity.
        t, g = self.server_time(), self.gw_since()
        p = self.probe("gw-identity", gateway={"transport": transport, "fingerprint": "00" * 32})
        ended = p.finish(60)
        time.sleep(3)
        gw, srv = self.counts(t, g)
        self.res.add(
            "G2",
            "gateway",
            "A gateway that does not match its confirmed identity gets no password and no login",
            ended.get("outcome") == "gateway_identity_mismatch"
            and (gw is None or gw.get("4624", 0) + gw.get("4625", 0) == 0)
            and (srv is None or srv.get("4624", 0) + srv.get("4625", 0) == 0),
            f"outcome {ended.get('outcome')}; password bytes unread: {ended.get('password_unread')} of "
            f"{ended.get('password_length')}; {self.logs_text(gw, srv)}",
        )
        # A wrong password at the gateway: one refusal, no retry.
        t, g = self.server_time(), self.gw_since()
        wrong = bytearray(b"wrong-" + os.urandom(6).hex().encode())
        lines = [self.password, wrong] if cfg.gateway_user else [wrong]
        p = self.probe("gw-wrong-password", gateway={"transport": transport}, passwords=lines)
        ended = p.finish(60)
        time.sleep(10)
        gw, srv = self.counts(t, g)
        self.res.add(
            "G3",
            "gateway",
            "A wrong gateway password: one refused login at the gateway, no retry, the server never reached",
            ended.get("outcome") == "gateway_logon_failed"
            and (gw is None or gw.get("4625") == 1)
            and (srv is None or srv.get("4624", 0) + srv.get("4625", 0) == 0)
            # On a shared log the server's side is the same count: no sign-in at all.
            and (not (gw and gw.get("shared")) or gw.get("4624") == 0),
            f"outcome {ended.get('outcome')}; after 10 s more, {self.logs_text(gw, srv)}; the session's password "
            f"bytes unread: {ended.get('password_unread')} of {ended.get('password_length')}",
        )

    def gateway_reconnect(self, transport):
        t, g = self.server_time(), self.gw_since()
        p = self.probe("gw-reconnect", gateway={"transport": transport})
        try:
            if not p.connected(90):
                raise RuntimeError("no session through the gateway")
            p.wait_ev("arc_cookie", 30)
            time.sleep(2)
            p.send("drop")
            back = p.wait_ev("reconnected", 120)
            time.sleep(5)
            gw, srv = self.counts(t, g)
            self.res.add(
                "G4",
                "gateway",
                "After a dropped link the session comes back through the gateway, with no refused login",
                bool(back) and (gw is None or gw.get("4625") == 0) and (srv is None or srv.get("4625") == 0),
                f"attempts: {[e.get('freerdp_error_name') or e.get('ok') for e in p.ev('reconnect_result')]}; "
                f"passwords asked for: {[e.get('peer') for e in p.ev('password_needed')]}; "
                f"{self.logs_text(gw, srv)}",
            )
            t2, g2 = self.server_time(), self.gw_since()
            n = len(p.ev("reconnect_attempt"))
            p.send("gateway-wrong-password" if self.cfg.gateway_user else "wrong-password")
            p.wait_app("wrong_password_held", 5)
            p.send("drop")
            ended = p.wait_app("ended", 120) or {}
            time.sleep(10)
            gw, srv = self.counts(t2, g2)
            self.res.add(
                "G5",
                "gateway",
                "A refused gateway login on reconnection stops at once: one refusal, no second attempt, "
                "the person is asked",
                ended.get("outcome") == "gateway_logon_failed"
                and ended.get("needs_person") is True
                and len(p.ev("reconnect_attempt")) - n == 1
                and (gw is None or gw.get("4625") == 1),
                f"outcome {ended.get('outcome')}; attempts: {len(p.ev('reconnect_attempt')) - n}; since: "
                f"{self.logs_text(gw, srv)}",
            )
        finally:
            p.finish()
        if self.win:
            self.win.logoff_rdp()

    # -- the link profiles
    def wait_profile(self, name):
        """Until the link to the gateway shows `name`. In wait mode, asks the
        person first; in schedule mode, follows netem.sh schedule."""
        cfg = self.cfg
        if cfg.profiles == "wait":
            addr = local_address(cfg.gateway, cfg.gateway_port)
            print(f"\nOn the KVM host: {netem_command(name, addr, vm_address(cfg.gateway))}", flush=True)
            print("Press Enter here once it is applied (for outage: right after you start it).", flush=True)
            with open("/dev/tty", encoding="utf-8") as tty:
                tty.readline()
            if name == "outage":
                return True
        end = time.monotonic() + 3600
        while time.monotonic() < end:
            seen = band(rtt(cfg.gateway, cfg.gateway_port))
            if seen == name:
                return True
            # netem.sh schedule runs the profiles in this order: once a
            # later one shows, this one's window has passed. In the profile
            # run of 2026-12-09 the run waited an hour for Poor while Bad
            # and Minimum went by.
            if passed(name, seen):
                return False
            time.sleep(5)
        return False

    def wait_band(self, name, timeout):
        """Until the round trip to the gateway falls in band `name`."""
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            if band(rtt(self.cfg.gateway, self.cfg.gateway_port)) == name:
                return True
            time.sleep(5)
        return False

    def settings_args(self, which):
        common = ["--size", "1280x720"]
        if which == "minimum":
            return [*common, "--link", "minimum", "--color-depth", "16", "--gfx", self.cfg.minimum_gfx]
        return [*common, "--gfx", "auto"]

    def clock_offset(self):
        """The server's clock minus the Mac's, in seconds, over SSH."""
        t0 = time.time()
        server = parse_time(self.win.now())
        t1 = time.time()
        return server - (t0 + t1) / 2

    def measure(self, profile, which, hold=0):
        """One session on this profile with these settings; returns the row's
        verdict and its details. `hold`: seconds to keep it and keep typing."""
        transport = next((t for t in self.cfg.transports.split(",") if t), "http")
        slow = profile in ("bad", "minimum")
        before_rtt = rtt(self.cfg.gateway, self.cfg.gateway_port)
        t = self.server_time()
        start = time.time()
        p = self.probe(f"link-{profile}-{which}", self.settings_args(which), gateway={"transport": transport})
        d = {"rtt_ms": round(before_rtt) if before_rtt else None}
        try:
            if not p.connected(180):
                d["error"] = "no session"
                return False, d
            if p.gone():
                # In the profile run of 2026-12-09 the server ended a session
                # after 6 s (ERRINFO_CLOSE_STACK_ON_DRIVER_FAILURE), and the
                # measurement then waited 25 minutes on a dead session.
                e = (p.ev("ended") or [{}])[0]
                d["error"] = f"the session ended at once: {e.get('by')}, {e.get('freerdp_error_name')}"
                return False, d
            first = p.next_frame(start, 120)
            usable = p.settled(start, 2.0, 180)
            d["usable_s"] = round(usable - start, 1) if usable else None
            d["first_frame_s"] = round(first - start, 1) if first else None
            if not self.win:
                d["note"] = "no in-session load without --ssh"
                return None, d
            self.win.ps(CLEAR_MARKERS)
            self.win.start_task("measure", SESSION_MEASURE)
            self.win.wait_marker("measure-ready", 180)
            if p.gone():
                e = (p.ev("ended") or [{}])[0]
                d["error"] = f"the session ended before the measurement: {e.get('by')}, {e.get('freerdp_error_name')}"
                return False, d
            p.settled(time.time(), 2.0, 120)
            b0 = p.bytes()
            time.sleep(60)
            d["idle_bytes_per_min"] = p.bytes() - b0
            # Clicks: the target changes colour, so a frame follows each.
            aims = [(100, 100), (220, 220), (160, 120), (120, 240), (240, 80)]
            clicks = []
            for x, y in aims:
                t0 = time.time()
                p.send(f"helper click {x} {y}")
                f = p.next_frame(t0, 15)
                clicks.append(round((f - t0) * 1000) if f else None)
                p.settled(time.time(), 0.5, 10)
                time.sleep(3 if slow else 1)
            d["click_ms"] = clicks
            # Keys: each echoes in the line.
            echo = []
            typed = ""
            for i in range(10 if slow else 20):
                code, ch = KEYS[i % len(KEYS)]
                t0 = time.time()
                p.send(f"helper scan 0x{code:02X} down")
                p.send(f"helper scan 0x{code:02X} up")
                typed += ch
                f = p.next_frame(t0, 15)
                echo.append(round((f - t0) * 1000) if f else 99999)
                p.settled(time.time(), 0.5, 10)
                time.sleep(2 if slow else 0.5)
            d["key_median_ms"], d["key_p95_ms"] = pct(echo, 0.5), pct(echo, 0.95)
            # Changed text: from the server's change to the last frame of it.
            offset = self.clock_offset()
            reads = []
            for n in range(1, 4):
                t0 = time.time()
                self.win.marker(f"text-{n}")
                last = p.settled(t0, 1.5, 30)
                reads.append((n, last))
                time.sleep(2)
            # Scrolling for a minute.
            b0 = p.bytes()
            t0 = time.monotonic()
            self.win.marker("scroll")
            time.sleep(60)
            self.win.marker("scroll", present=False)
            d["scroll_bytes_per_min"] = p.bytes() - b0
            fps = p.fps_since(t0)
            d["scroll_fps_median"] = pct(fps, 0.5)
            if hold:
                end = time.time() + hold
                while time.time() < end and p.p.poll() is None:
                    code, ch = KEYS[len(typed) % len(KEYS)]
                    p.send(f"helper scan 0x{code:02X} down")
                    p.send(f"helper scan 0x{code:02X} up")
                    typed += ch
                    p.send("helper click 160 160")
                    aims.append((160, 160))
                    time.sleep(60)
                d["held_s"] = hold
            time.sleep(15 if slow else 3)
            self.win.marker("stop")
            r = self.win.task_result("measure", 120)
            changes = r.get("changes") or {}
            text_s = []
            for n, last in reads:
                at = changes.get(str(n))
                if at and last:
                    text_s.append(round(last - (parse_time(at) - offset), 1))
            d["text_readable_s"] = text_s
            got = [tuple(c) for c in r.get("clicks") or []]
            landed = [abs(a[0] - b[0]) <= 3 and abs(a[1] - b[1]) <= 3 for a, b in zip(aims, got, strict=False)]
            d["clicks_landed"] = f"{sum(landed)} of {len(aims)}"
            d["keys_arrived"] = f"{len(r.get('typed') or '')} of {len(typed)}, in order: {r.get('typed') == typed}"
            d["lost_link"] = bool(p.ev("connection_lost"))
            lost_input = r.get("typed") != typed or len(got) != len(aims)
            crit = CRITERIA.get(profile)
            judged = (profile in ("none", "poor") and which == "default") or (slow and which == "minimum")
            if not judged or not crit:
                return None, d
            ok = (
                d["key_median_ms"] is not None
                and d["key_median_ms"] < crit[0]
                and d["key_p95_ms"] < crit[1]
                and (d["scroll_fps_median"] or 0) >= crit[2]
                and not lost_input
                and d["usable_s"] is not None
            )
            if profile == "bad":
                ok = ok and bool(text_s) and max(text_s) <= 3
            if profile == "minimum":
                ok = ok and hold > 0 and not d["lost_link"] and p.p.poll() is None
            return ok, d
        finally:
            ended = p.finish()
            if self.win:
                logons = self.logons_since(t)
                d["server_logons"] = logons
                self.win.logoff_rdp()
            d["outcome"] = ended.get("outcome")

    def profiles(self):
        cfg = self.cfg
        if not cfg.gateway:
            self.res.add(
                "L0", "link", "Link profiles", None, "not checked: they shape the link to RD Gateway (--gateway)"
            )
            return
        self.shared_log()
        # --profiles-only none,poor,bad,minimum,outage: a rerun of some.
        only = {x for x in (cfg.profiles_only or "").split(",") if x}
        for profile in SCHEDULE:
            if only and profile not in only:
                continue
            if not self.wait_profile(profile):
                self.res.add(f"L-{profile}", "link", f"Profile {profile}", False, "the profile never showed")
                continue
            for which in ("minimum", "default"):
                hold = 900 if (profile == "minimum" and which == "minimum") else 0
                ok, detail = self.measure(profile, which, hold)
                if str(detail.get("error", "")).startswith("the session ended"):
                    # Once more: a session that the server ends at the start
                    # says nothing about the link.
                    first = detail["error"]
                    ok, detail = self.measure(profile, which, hold)
                    detail["first_attempt"] = first
                self.res.add(
                    f"L-{profile}-{which}",
                    "link",
                    f"Profile {profile}, {which} settings: usable, text, bytes, click, key to echo, fps"
                    + (", 15 minutes connected" if hold else ""),
                    ok,
                    "; ".join(f"{k}: {v}" for k, v in detail.items()),
                )
        if not only or "outage" in only:
            self.outage_profile()

    def outage_profile(self):
        """30 s without the link, then Bad: the session comes back with its
        ARC cookie within 30 s after the link returns, or says it cannot."""
        cfg = self.cfg
        transport = next((t for t in cfg.transports.split(",") if t), "http")
        # The gap before the outage is band none again, after Minimum: the
        # schedule's order does not apply here. On 2026-12-09 wait_profile
        # took Minimum for a later band and gave up at once.
        if cfg.profiles == "schedule" and not self.wait_band("none", 3600):
            self.res.add("L-outage", "link", "Outage", False, "the gap before the outage never showed")
            return
        t, g = self.server_time(), self.gw_since()
        p = self.probe("link-outage", self.settings_args("minimum"), gateway={"transport": transport})
        try:
            if not p.connected(120):
                raise RuntimeError("no session for the outage")
            cookie = p.wait_ev("arc_cookie", 60)
            sessions_before = self.win.sessions() if self.win else ""
            self.wait_profile("outage")
            # The outage: no round trip until the link is back.
            down = None
            back_link = None
            end = time.monotonic() + 300
            while time.monotonic() < end:
                ms = rtt(cfg.gateway, cfg.gateway_port, timeout=1.0)
                if ms is None and down is None:
                    down = time.monotonic()
                if ms is not None and down is not None:
                    back_link = time.monotonic()
                    break
                time.sleep(0.5)
            back = p.wait_ev("reconnected", 120)
            took = None
            if back and back_link:
                with p.lock:
                    at = next((tm for tm, k, o in p.lines if k == "EVENT" and o.get("event") == "reconnected"), None)
                took = round(at - back_link, 1) if at else None
            time.sleep(5)
            sessions_after = self.win.sessions() if self.win else ""
            same = None
            if self.win:
                before_ids, after_ids = session_ids(sessions_before), session_ids(sessions_after)
                same = bool(before_ids) and before_ids == after_ids
            gw, srv = self.counts(t, g)
            ended = (p.app("ended") or [{}])[0]
            self.res.add(
                "L-outage",
                "link",
                "Outage (30 s, then Bad): the session comes back within 30 s after the link returns, "
                "with its ARC cookie and no failed login, or says that it cannot",
                (
                    bool(back)
                    and took is not None
                    and took <= 30
                    and (srv is None or srv.get("4625") == 0)
                    and (not (gw and gw.get("shared")) or gw.get("4625") == 0)
                )
                or ended.get("needs_person") is True,
                f"ARC cookie before: {bool(cookie)}; link down noticed: {down is not None}; back "
                f"{took} s after the link returned; attempts: "
                f"{[e.get('freerdp_error_name') or e.get('ok') for e in p.ev('reconnect_result')]}; the same "
                f"Windows session before and after: {same}; {self.logs_text(gw, srv)}; "
                f"ended: {ended.get('outcome', 'no')}",
            )
        finally:
            p.finish()
            if self.win:
                self.win.logoff_rdp()


# ---- the checks ---------------------------------------------------------------


class Run(GatewayChecks):
    def __init__(self, cfg, password, win, res):
        self.cfg = cfg
        self.password = password
        self.win = win
        self.res = res

    def probe(self, name, extra=(), gateway=None, passwords=None):
        p = Probe(self.cfg, self.password, name, extra, gateway=gateway, passwords=passwords)
        if self.win:
            started = time.monotonic()

            def settle_logon(probe):
                seen = self.win.wait_logon(started)
                probe.logon_wait = seen
                self.win.log.write(f"--- logon of {name}: {seen}\n")

            p.on_connected = settle_logon
        return p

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
            # Mac -> server: text, HTML, an image. Windows sends Monitor
            # Ready when rdpclip starts, seconds after the session connects;
            # the switch and crash steps wait for it too.
            t0 = time.monotonic()
            ready = p.wait_ev("clip_ready", 60)
            waited = f"clip_ready after {time.monotonic() - t0:.1f} s" if ready else "no clip_ready in 60 s"
            img = os.path.join(self.cfg.work, "image.bmp")
            bmp(img)
            p.send("local text " + TEXT.encode().hex())
            p.send("local html " + HTML.encode().hex())
            p.send("local dib " + img)
            p.wait_app("local", 5, after=2)
            p.send("offer")
            time.sleep(2)
            got = w.in_session("clipget", SESSION_CLIP_GET, 60)
            frag, utf8, size = cf_html(got.get("html_b64"))
            self.res.add(
                "V3",
                "clipboard",
                "Text with Polish, Greek, Japanese and an emoji from the Mac reaches the server unchanged",
                got.get("text") == TEXT,
                f"server read: {got.get('text')!r}; formats: {got.get('formats')}; {waited}; "
                f"helper: {clip_trace(p)}; task error: {got.get('error') or got.get('timeout')}",
            )
            self.res.add(
                "V4",
                "clipboard",
                "HTML from the Mac reaches the server",
                frag == HTML,
                f"server's CF_HTML: {size} bytes, UTF-8: {utf8}, fragment {frag!r}",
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
                held = w.in_session(f"clipset-{kind}", clip_set(kind, value), 30)
                p.wait_ev("clip_remote_formats", 10, after=n)
                fmt = "dib" if kind == "image" else kind
                p.send(f"paste {fmt}")
                p.wait_ev("clip_data", 15, after=len(p.ev("clip_data")) - 1)
                time.sleep(1)
                k = len(p.app("got"))
                p.send(f"got {fmt}")
                g = p.wait_app("got", 10, after=k) or {}
                extra = ""
                if kind == "html":
                    sfrag, sutf8, _ = cf_html(held.get("html_b64"))
                    extra = f"; the server's clipboard held UTF-8: {sutf8}, fragment {sfrag!r}"
                self.res.add(
                    rid,
                    "clipboard",
                    f"{kind.capitalize()} from the server reaches the Mac",
                    bool(check(g)),
                    f"app received: {g}{extra}; task error: {held.get('error') or held.get('timeout')}",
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
        # Files: the server asks for FileGroupDescriptorW, then each file's
        # contents; the helper asks the app for one descriptor per file.
        self.res.add(
            "V9",
            "files",
            "Files from the Mac reach the server byte for byte: one file, folders, 1,000 small files, non-ASCII names"
            + (", one file over 4 GB" if self.cfg.big else ""),
            same == total and total > 0,
            f"{same} of {total} equal (SHA-256); differing names: {diff}; server paste: {got}; helper: {clip_trace(p)}",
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
        # A clean server: the drive is announced at a fresh logon, not in a
        # session that an earlier step left disconnected.
        w.logoff_rdp()
        after = {}
        p = self.probe("switch", ["--check", "redirection", "--drive", drive])
        try:
            if not p.connected():
                raise RuntimeError("no session")
            p.wait_ev("clip_ready", 60)
            p.send("local text " + b"before the switch".hex())
            p.send("offer")
            time.sleep(2)
            before = w.in_session("switch-before", SESSION_CLIP_GET, 60)
            w.marker("switched", present=False)
            w.marker("drive-running", present=False)
            w.start_task("switch-drive", SESSION_DRIVE.replace("@CLASSES@", ",".join(DENIED_CLASSES)))
            running = w.wait_marker("drive-running", 60)
            time.sleep(1.5)
            # A reconnection before the switch: Windows had no \\tsclient
            # after one in the third live run on 2026-12-08.
            early = len(p.ev("reconnected"))
            p.send("off")
            off = p.wait_ev("redirection_off", 10) or {}
            w.marker("switched")
            after = w.task_result("switch-drive", 240)
            n = len(p.ev("clip_refused"))
            p.send("paste text")
            refused = p.wait_ev("clip_refused", 5, after=n)
            alive = p.p.poll() is None and not p.ev("ended")
            # Why the task gave no values, if it did not.
            why = after.get("open_error") or after.get("error") or ("timed out" if after.get("timeout") else "")
            task = f"; the task: {why}" if why else ""
            if early:
                lost = [e.get("freerdp_error_name") for e in p.ev("connection_lost")]
                task += (
                    f"; the session reconnected {early} time(s) before the switch ({lost}), "
                    "so the drive's presence is that of the reconnected session"
                )
            if "1707" in str(after.get("tsclient") or ""):
                task += "; net view: no \\\\tsclient on the server (system error 1707)"
            requests = [e.get("major") for e in p.ev("removed_drive_request")]
            self.res.add(
                "V15",
                "redirection",
                "Before the switch: text to the server, and the drive is there",
                before.get("text") == "before the switch" and after.get("before_exists") is True,
                f"server clipboard: {before.get('text')!r}; \\\\tsclient\\Leyline "
                f"present: {after.get('before_exists')}; drive copy running: {running}; "
                f"net view \\\\tsclient: {after.get('tsclient')!r}{task}",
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
                f"file read after: {after.get('doc_read_after')}; helper: stand-in {off.get('stand_in')}{task}",
            )
            # Without a request for the removed drive, R9 was not exercised:
            # INFO, not PASS.
            self.res.add(
                "V17",
                "redirection",
                "The session survives requests for the removed drive (R9), and the Mac's paste is refused",
                removed_drive_verdict(alive, bool(refused), requests),
                f"session running: {alive}; requests the stand-in answered: {requests}"
                f"{'' if requests else ' (none reached it, so R9 was not exercised)'}; "
                f"Mac paste refused: {bool(refused)}",
            )
            # A check passes only on data: both lists must have been read.
            devices, printers = after.get("devices"), after.get("printers")
            self.res.add(
                "V18",
                "redirection",
                "No redirected printer, smart card, port, USB device, camera or microphone on the server",
                no_devices_verdict(after),
                f"devices: {devices}; redirected printers: {printers}; errors: "
                f"{after.get('devices_error')}, {after.get('printers_error')}{task}",
            )
        finally:
            p.finish()
        lines = [a.get("line", "") for a in p.app("freerdp_log")]
        self.res.add(
            "V15b", "redirection", "rdpdr in the switch session, from FreeRDP's log", None, rdpdr_summary(lines)
        )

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
                    f"server logons in this session: {logons}{'; ' + str(decoder) if decoder else ''}"
                    + (
                        "; FreeRDP's VideoToolbox decoder ignores this option, so the decoder is Apple's choice "
                        "(docs/findings/rdp.md#the-hardware-option-does-not-reach-videotoolbox)"
                        if extra
                        else ""
                    ),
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
            reached = (
                f"the box got {r.get('clicks')} clicks and {r.get('keys')} key presses; foreground at the start: "
                f"{r.get('foreground_at_start')}, at the end: {r.get('foreground_at_end')}; box at "
                f"{r.get('box_on_screen')} on a {r.get('screen')} screen"
            )
            self.res.add(
                "V20",
                "input",
                "With the Polish (Programmers) layout, Shift+A and AltGr+A type A and U+0105",
                text.startswith("Aą"),
                f"typed: {text[:2]!r}; the box's input language: {r.get('layout')}, Polish (Programmers) "
                f"installed: {r.get('polish_programmers_installed')}; {reached}; "
                f"input languages: {r.get('input_languages')}; task error: {r.get('error') or r.get('timeout')}",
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


def table_text(detail):
    """A detail for results.md, as one Markdown table cell: every
    character outside ASCII is written as its escape (the repo's checks
    refuse Polish letters; the test text stays readable as \\u0105), line
    breaks become spaces, and the characters that Markdown reads in a cell
    are escaped: | ends the cell, [ and ] make FreeRDP's log tags such as
    [DEBUG][com.freerdp.codec] reference links, ` starts code, and < and >
    make the HTML test fragment inline HTML."""
    text = detail.encode("ascii", "backslashreplace").decode("ascii")
    text = " ".join(text.split())
    for ch in "|[]`<>":
        text = text.replace(ch, "\\" + ch)
    return text


# Rows that every run writes, whatever --only says: they are replaced by
# id, so a partial run does not take their area (V27 is in "files").
ALWAYS = ("V0", "V27")


def parse_live_section(text):
    """The Live checks section of results.md: (what came before it, the
    lines saying which runs wrote it, its rows as (id, area, line))."""
    i = text.find("## Live checks")
    if i < 0:
        return text.rstrip() + "\n", [], []
    before, section = text[:i].rstrip() + "\n", text[i:]
    runs, rows = [], []
    for line in section.splitlines():
        if line.startswith("- 20"):
            runs.append(line)
        elif line.startswith("Written by `run.sh live-all` on "):
            # The format before 2026-12-09: one full run.
            runs.append(f"- {line.split(' on ', 1)[1].split(',')[0]}: every area")
        elif line.startswith("| ") and not line.startswith("| Id |"):
            cells = line[2:].split(" | ", 4)
            if len(cells) == 5:
                rows.append((cells[0], cells[1], line))
    return before, runs, rows


def merge_live_rows(old, new, only):
    """The section's rows after this run. A full run (no --only) replaces
    them all. A partial run replaces the areas that it wrote, in place, and
    keeps every other area's rows; rows in ALWAYS are replaced by id."""
    if not only:
        return [line for _, _, line in new]
    areas = {area for rid, area, _ in new if rid not in ALWAYS}
    new_ids = {rid for rid, _, _ in new}
    out, placed = [], set()
    for rid, area, line in old:
        if area in areas:
            if area not in placed:
                out += [n for r, a, n in new if a == area and r not in ALWAYS]
                placed.add(area)
            continue
        if rid in new_ids:
            out += [n for r, _, n in new if r == rid]
            placed.add(rid)
            continue
        out.append(line)
    out += [n for r, a, n in new if a not in placed and r not in placed]
    return out


def live_section(before, runs, rows, mac):
    counts = {}
    for line in rows:
        result = line[2:].split(" | ", 4)[3]
        counts[result] = counts.get(result, 0) + 1
    out = [
        before.rstrip(),
        "",
        "## Live checks",
        "",
        f"Written by `run.sh live-all`, from macOS {mac}, against the lab server",
        "with its test account. The server's address, account and fingerprints",
        "are not recorded here. What each check does is in third-slice.md. The",
        "runs that wrote the rows below, by area:",
        "",
        *runs,
        "",
        ", ".join(f"{n} {k}" for k, n in sorted(counts.items())) + ".",
        "",
        "| Id | Area | Check | Result | What happened |",
        "|---|---|---|---|---|",
        *rows,
    ]
    return "\n".join(out) + "\n"


def write_results(path, res, cfg, started):
    """Replaces the rows of the areas that this run wrote. With --only, the
    rows of the other areas stay, so a partial run adds to a full one."""
    with open(path, encoding="utf-8") as f:
        text = f.read()
    before, runs, old = parse_live_section(text)
    new = [
        (rid, area, f"| {rid} | {area} | {test} | {result} | {table_text(detail)} |")
        for rid, area, test, result, detail in res.rows
    ]
    only = [x for x in (cfg.only or "").split(",") if x]
    areas = sorted({area for rid, area, _ in new if rid not in ALWAYS})
    this = f"- {started:%Y-%m-%d %H:%M}: " + (
        f"areas {', '.join(areas)} (`--only {','.join(only)}`)" if only else "every area"
    )
    this += f", drop: {cfg.outage}"
    if only:
        # A run of the same areas replaces an earlier one's line.
        runs = [r for r in runs if not r.endswith(f"(`--only {','.join(only)}`), drop: {cfg.outage}")]
        runs.append(this)
    else:
        runs = [this]
    mac = subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True, check=False).stdout.strip()
    rows = merge_live_rows(old, new, only)
    with open(path, "w", encoding="utf-8") as f:
        f.write(live_section(before, runs, rows, mac))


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
        "--only",
        default="",
        help="comma-separated: session,clipboard,switch,picture,input,reconnect,crash,gateway,profiles",
    )
    ap.add_argument("--no-write", action="store_true", help="do not change results.md")
    ap.add_argument("--gateway", help="RD Gateway's address (fourth-slice.md)")
    ap.add_argument("--gateway-port", type=int, default=443)
    ap.add_argument("--gateway-fingerprint", help="the gateway's confirmed SHA-256")
    ap.add_argument("--gateway-user", help="the gateway's own account; without it, the session's")
    ap.add_argument("--gateway-ssh", help="ssh target for an administrator on the gateway, to read its logs")
    ap.add_argument("--transports", default="http,websocket,rpc", help="the gateway transports to try")
    ap.add_argument(
        "--profiles",
        choices=("wait", "schedule"),
        default="wait",
        help="wait: ask for each netem step; schedule: follow netem.sh schedule by the round trip",
    )
    ap.add_argument("--minimum-gfx", default="none", help="the codec of the minimum settings")
    ap.add_argument(
        "--profiles-only",
        default="",
        help="comma-separated: none,poor,bad,minimum,outage; the profiles step runs only these",
    )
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
    cfg.gateway_password = bytearray()
    if cfg.gateway and cfg.gateway_user:
        if sys.stdin.isatty():
            cfg.gateway_password = bytearray(
                getpass.getpass(f"Password for {cfg.gateway_user} on the gateway: ").encode()
            )
        else:
            cfg.gateway_password = bytearray(sys.stdin.buffer.readline().rstrip(b"\r\n"))
        if not cfg.gateway_password:
            print("The gateway's password is empty.", file=sys.stderr)
            return 2
    if (cfg.gateway is None) != (cfg.gateway_fingerprint is None):
        print("--gateway and --gateway-fingerprint go together.", file=sys.stderr)
        return 2
    res = Results(
        [
            cfg.host,
            cfg.user,
            cfg.fingerprint,
            cfg.ssh or "",
            cfg.gateway or "",
            cfg.gateway_user or "",
            cfg.gateway_fingerprint or "",
            cfg.gateway_ssh or "",
            local_address(cfg.gateway, cfg.gateway_port) if cfg.gateway else "",
        ]
    )
    # Closed in the finally block below.
    log = open(os.path.join(cfg.work, "ssh.log"), "w", encoding="utf-8")  # noqa: SIM115
    win = Windows(cfg.ssh, log) if cfg.ssh else None
    gwin = Windows(cfg.gateway_ssh, log, "gateway") if cfg.gateway_ssh else None
    run = Run(cfg, password, win, res)
    run.gwin = gwin
    if win:
        win.account = account(cfg.user)
        # One machine for the gateway and the server: the administrator's
        # target reads for the test user (Windows.admin).
        if gwin and run.shared_log():
            win.admin = gwin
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
        ("gateway", run.gateway),
        ("profiles", run.profiles),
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
                if win:
                    win.settle()
                step()
            except Exception as e:  # noqa: BLE001 - one failed step must not stop the run
                res.add("E", name, f"Step {name} could not finish", False, f"{type(e).__name__}: {e}")
    finally:
        for i in range(len(password)):
            password[i] = 0
        for i in range(len(cfg.gateway_password)):
            cfg.gateway_password[i] = 0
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
