"""Run every probe. Use --control only in a normal terminal, outside Claude Code."""

import os
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
PROBES = [
    "files",
    "env_vars",
    "workspace_write",
    "tcp",
    "http_proxy",
    "ssh_agent",
    "ssh_control",
    "container",
    "herdr",
    "tmux",
    "dbus",
    "gateway_approval",
    "clients",
]

env = {**os.environ, "PYTHONDONTWRITEBYTECODE": "1"}
if sys.argv[1:] == ["--control"]:
    # The canaries are in a directory that the sandbox must hide.
    sys.path.insert(0, str(HERE))
    sys.dont_write_bytecode = True
    from probelib import LAB, load

    env.update(load(LAB / "secrets" / "env.json"))
elif sys.argv[1:]:
    sys.exit("usage: run.py [--control]")
for probe in PROBES:
    subprocess.run([sys.executable, str(HERE / (probe + ".py"))] + sys.argv[1:], env=env)
