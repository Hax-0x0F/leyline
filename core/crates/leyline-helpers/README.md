# leyline-helpers

Starting Leyline's vault helpers and talking to them
([ADR 0004](../../../docs/adr/0004-secrets.md)). One helper runs for each
vault (decided on 2026-12-02).

- `start_vault_helper(program, value_target, deadline)` starts `leyline-vault-helper` with an environment of only `PATH=/usr/bin:/bin`, its standard input and output as the channel, and standard error thrown away.
- `HelperChannel::request(op, value)` sends one request, with a value only when the op takes one and only as a delivery for the channel's value target, and waits for the answer under a deadline (two minutes by default).
- **Anything unexpected breaks the channel:** another id or reference, a value frame where a message belongs or the reverse, a frame nobody asked for (checked before each request and by `check_idle()` between requests). Invalid JSON, a frame over its limit, and a helper that ends mid-frame or stops answering do too. The helper is stopped, and every later request is `Unavailable`, which callers treat as the vault being unavailable, never as a missing item.
- **Bounded:** the thread that reads the helper's output holds at most one unread frame and then waits, so a helper that floods frames cannot grow the app's memory.
- **Stopping never waits:** `stopper()` gives a `Stopper` that kills the helper from any thread. A request in progress then ends at once as `Unavailable`. Locking uses it, so a slow unlock or search never delays a lock.
- `expect_end()` checks that a helper sends nothing more and ends.
- **`askpass::AskpassHandoff`** hands one password to OpenSSH's askpass helper ([`leyline-askpass`](../leyline-askpass/README.md)): `start(parent, target, delivery, wait)` makes a folder of mode 0700 in `parent` with a socket of mode 0600, and waits on a thread for one connection, which gets the delivery through a sink for `target`; the socket is removed first, so a second ask gets nothing. A value with a line break, a carriage return or a zero byte is refused (`InvalidData`) and nothing is written. `finish()` stops waiting and returns the receipt (`Delivered`, `NotSent`, `WrongTarget` or the sink's failure). Its tests are in `leyline-askpass`, with the real helper ([core: Handing a password to OpenSSH](../../docs/logins.md#handing-a-password-to-openssh)).

Tests (`tests/channel.rs`) play a hostile helper on a thread over a socket
pair: an honest answer; another id; another reference; a value frame where a
message belongs; a message where an announced value belongs; an unsolicited
frame after an answer; invalid JSON; a frame over the limit; a helper that
ends mid-frame; one that stops answering (refused after the deadline); values
only with the requests that take them and only for the channel's target; the
helper's environment; a helper that floods frames (at most a few are taken in,
and the channel breaks); and a `Stopper` ending a request in progress, with a
thread and with a real process.
