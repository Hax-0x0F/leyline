# leyline-askpass

OpenSSH's askpass helper for Leyline ([ADR 0004](../../../docs/adr/0004-secrets.md),
[prototype 5](../../../prototypes/05-logins/README.md)): the macOS shell
starts `ssh` with `SSH_ASKPASS` naming this program,
`SSH_ASKPASS_REQUIRE=force` and `LEYLINE_ASKPASS_SOCKET` naming a private
unix socket that the app made for one approved attempt
(`leyline_helpers::askpass`). When `ssh` asks for the password, the program
connects once, reads the value and its line break, and writes them to its
standard output, which `ssh` reads. The password is never an argument or an
environment value.

- It prints nothing else, and nothing at all on any failure (no socket, no answer within 30 seconds, a value over 64 KiB or not ended by a line break), so `ssh` gets no password and makes no attempt.
- The prompt in its arguments is ignored. OpenSSH's options in the shell (`StrictHostKeyChecking=yes`, no keys, no keyboard-interactive) leave the password prompt as the only question.
- Core dumps are off (`RLIMIT_CORE` 0), and its buffer is allocated once and cleared with `zeroize` (best effort).
- It depends on no workspace code and not on `leyline-sealed`.

Tests (`tests/askpass.rs`) run the real binary against `AskpassHandoff`:
the value goes once with its exact bytes and the socket is removed (folder
0700, socket 0600); nothing goes when `ssh` never asks, or after the wait;
a value for another target never reaches the helper; a value with a line
break, carriage return or zero byte is refused with nothing written; the
helper without a socket prints nothing; a parent that cannot hold the
socket cancels the delivery.
