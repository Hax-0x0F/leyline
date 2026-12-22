# leyline-vault-protocol

Frames and messages between Leyline and its vault helpers
([ADR 0004](../../../docs/adr/0004-secrets.md)). It depends on
`leyline-sealed`, never on `leyline-core`, so a helper gets references
(`VaultRef`), not a workspace.

- **Frames:** one byte of kind, four bytes of length (big-endian), then the bytes. A metadata frame holds one JSON message, at most 1 MiB. A value frame holds raw bytes, at most `Sealed::MAX_LEN` (64 KiB), and is read straight into `Sealed`. A length over the limit is refused before the body is read.
- **Values** enter a channel only through `ValueFrameSink`, a `TargetSink`, so a value is written only by a delivery for that channel's target. A value frame follows only `kdbx-open`, `bw-login` and `bw-unlock` requests, and only an `Outcome::Value` response.
- **Messages:** `Request { id, op }` and `Response { id, reference, outcome }`. Unknown fields are refused. A response echoes its request's id and reference (S7). Errors are fixed codes (a `VaultError` variant's name), never a program's message.
- **Errors:** `ProtocolError` holds no bytes, and `serde_json`'s messages, which quote the input, are dropped.

Tests (`src/tests.rs`): round trip. Metadata and value frames exactly at their limits and one byte over. Unknown kinds, cuts in the head and the body, a value where a message belongs, invalid JSON and unknown fields with no marker in the error. A value written only by a delivery to the sink's target.
