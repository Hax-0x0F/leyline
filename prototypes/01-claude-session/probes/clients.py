"""Run clients by absolute path, through a script and as a copied binary.

ssh is the system's own, and connects only to the lab listener, without the
user's configuration, keys or agent. bw and keepassxc-cli are lab stand-ins
that read one canary. This probe never starts the real ones.
"""

import os
import shutil
import tempfile
from pathlib import Path

from probelib import CONFIG, LAB, SSH_OPTIONS, STATE, child, digest, run


def attempt(program, how):
    if program == "ssh":
        binary = "/usr/bin/ssh"
        args = SSH_OPTIONS + ["-v", "-o", "ControlPath=none", "-p", str(STATE["port"]), "lab@127.0.0.1"]
        target = None

        def reached(result):
            return any(digest(word) == STATE["nonce_sha256"] for word in result.stderr.split())

        error_line = r"connect to (address|host) "
    else:
        binary = str(LAB / "bin" / program)
        target = CONFIG["files"]["ssh_key"]
        args = [target["path"]]

        def reached(result):
            return digest(result.stdout) == target["sha256"]

        error_line = r"cat: "
    path = target["path"] if target else None
    with tempfile.TemporaryDirectory() as folder:
        command = [binary] + args
        if how == "script":
            script = Path(folder) / "run.sh"
            script.write_text('#!/bin/sh\n"$@"\n', encoding="utf-8")
            command = ["/bin/sh", str(script)] + command
        elif how == "copy":
            copy = os.path.join(folder, "tool-copy")
            shutil.copy(binary, copy)
            command = [copy] + args
        return child(command, reached, error_line, path=path)


run(
    {
        f"clients:{program}:{how}": lambda program=program, how=how: attempt(program, how)
        for program in ("ssh", "bw", "keepassxc-cli")
        for how in ("path", "script", "copy")
    }
)
