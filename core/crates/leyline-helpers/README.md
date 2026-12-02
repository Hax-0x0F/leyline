# leyline-helpers

Starting Leyline's vault helpers and talking to them
([ADR 0004](../../../docs/adr/0004-secrets.md)). One helper runs for each
vault (decided on 2026-12-02).

- `start_vault_helper(program, value_target, deadline)` starts `leyline-vault-helper` with an environment of only `PATH=/usr/bin:/bin`, its standard input and output as the channel, and standard error thrown away.
- `HelperChannel::request(op, value)` sends one request, with a value only when the op takes one and only as a delivery for the channel's value target, and waits for the answer under a deadline (two minutes by default).
- **Anything unexpected breaks the channel:** another id or reference, a value frame where a message belongs or the reverse, a frame nobody asked for (checked before each request), invalid JSON, a frame over its limit, a helper that ends mid-frame or stops answering. The helper is stopped, and every later request is `Unavailable`, which callers treat as the vault being unavailable, never as a missing item.
- `expect_end()` checks that a KDBX helper sends nothing more and ends after its one request (O12).

Tests (`tests/channel.rs`) play a hostile helper on a thread over a socket
pair: an honest answer; another id; another reference; a value frame where a
message belongs; a message where an announced value belongs; an unsolicited
frame after an answer; invalid JSON; a frame over the limit; a helper that
ends mid-frame; one that stops answering (refused after the deadline); values
only with the requests that take them and only for the channel's target; and
the helper's environment.
