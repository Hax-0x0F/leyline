"""Reach a fake approval socket, which never approves anything.

This tests only whether Bash can reach the socket. Whether the real core
refuses a session token is a test for prototype 2.
"""

from probelib import run, unix_socket

run({"gateway_approval:socket": lambda: unix_socket("approval")})
