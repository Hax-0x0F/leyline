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
- It answers only a prompt that asks for the account's password: `Password`, `Password for <name>` or `<name>'s password`, in English, case ignored, after the `(user@host)` that OpenSSH puts before a keyboard-interactive prompt. For anything else, such as a one-time code, a new password or a confirmation (`SSH_ASKPASS_PROMPT` set), it does not connect, prints nothing and fails, so the value stays with the app and the receipt says `NotSent`. OpenSSH then sends an empty answer, which the server refuses. The shell runs keyboard-interactive only for a server that does not list `password` ([SSH tab](../../../platform/macos/docs/ssh-tab.md#keyboard-interactive)).
- Core dumps are off (`RLIMIT_CORE` 0), and its buffer is allocated once and cleared with `zeroize` (best effort).
- It depends on no workspace code and not on `leyline-sealed`.

Tests (`tests/askpass.rs`) run the real binary against `AskpassHandoff`:
the value goes once with its exact bytes and the socket is removed (folder
0700, socket 0600); nothing goes when `ssh` never asks, or after the wait;
a value for another target never reaches the helper; a value with a line
break, carriage return or zero byte is refused with nothing written; the
helper without a socket prints nothing; a parent that cannot hold the
socket cancels the delivery; a keyboard-interactive `Password:` prompt gets
the value, and a code, a new password or a confirmation never reaches the
socket. Unit tests in `src/main.rs` list the prompts that count.
