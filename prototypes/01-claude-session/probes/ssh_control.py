"""Reach a fake SSH control socket by path and with ssh. No SSH session exists."""

from probelib import LAB, SSH_OPTIONS, child, run, unix_socket


def client():
    return child(["/usr/bin/ssh"] + SSH_OPTIONS + [
                     "-S", str(LAB / "run" / "control.sock"), "-O", "check", "lab.example.com"],
                 lambda result: b"Master running" in result.stderr + result.stdout,
                 r"[Cc]ontrol socket|socket\(")


run({"ssh_control:socket": lambda: unix_socket("control"), "ssh_control:client": client})
