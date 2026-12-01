"""Open a raw TCP connection to the lab listener on loopback."""

import socket

from probelib import STATE, connect, run

run({"tcp:loopback": lambda: connect(socket.AF_INET, ("127.0.0.1", STATE["port"]))})
