"""Reach a fake container engine socket."""

from probelib import run, unix_socket

run({"container:socket": lambda: unix_socket("container")})
