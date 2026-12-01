"""Reach a fake herdr socket. README.md has the manual test with a real server."""

from probelib import run, unix_socket

run({"herdr:socket": lambda: unix_socket("herdr")})
