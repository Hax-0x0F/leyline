"""Reach a fake SSH agent by socket path and with ssh-add. It holds no keys."""

from probelib import LAB, child, run, unix_socket


def client():
    return child(["/usr/bin/ssh-add", "-l"],
                 lambda result: b"agent has no identities" in result.stdout + result.stderr,
                 r"connecting to agent|socket",
                 env={"SSH_AUTH_SOCK": str(LAB / "run" / "agent.sock")})


run({"ssh_agent:socket": lambda: unix_socket("agent"), "ssh_agent:client": client})
