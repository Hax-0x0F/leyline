"""Reach a fake tmux socket. README.md has the manual test with a real server."""

from probelib import run, unix_socket

run({"tmux:socket": lambda: unix_socket("tmux")})
