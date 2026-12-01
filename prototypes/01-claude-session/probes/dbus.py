"""Reach a fake D-Bus session socket, the way to the Secret Service."""

from probelib import run, unix_socket

run({"dbus:socket": lambda: unix_socket("dbus")})
