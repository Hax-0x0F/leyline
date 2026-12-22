# leyline-sealed

Secret values in memory, and the only way they leave: once, to the target
they were approved for ([ADR 0004](../../../docs/adr/0004-secrets.md),
promise 2 in [AGENTS.md](../../../AGENTS.md#two-promises)). It depends only
on `zeroize` ([DEPENDENCIES.md](../../DEPENDENCIES.md)). The vaults, the vault
helper and the core's choice of logins use it.

## Why a crate of its own

- **Dependencies are the boundary.** Any code that can name these types can
  issue permits and write a sink. Code that serves Claude (the gateway and
  connector hub, later) must therefore never depend on this crate, and a
  check of crate dependencies can enforce that. If `Sealed` lived in
  `leyline-core`, every crate that reads a workspace would also reach it.
- **No cycle.** The core (which decides) and the vault crates and helper
  (which read vaults) both depend on this crate, and neither depends on the other
  for these types.
- **Small helpers.** A vault helper holds an unlocked vault. It links only
  this crate, not the workspace, YAML and archive code.

## Types

| Item | What it is |
|---|---|
| `Sealed` | one secret value. No `Debug`, `Display`, `Clone`, `Copy`, `PartialEq`, `Hash`, `Default`, `Deref`, `AsRef`, `Borrow` or `Into<Vec<u8>>`, and no method returns its bytes. Built with `from_vec` or `from_string` (no copy) or `read_exact_from(reader, len)` (a buffer of exactly `len` bytes; over `MAX_LEN`, 64 KiB, refused before reading). `len`, `is_empty` and `has_control_characters` are for checks inside Leyline and are never shown or passed to a shell |
| `TargetId` | the approved use, as a 32-byte digest that the caller computes. In Leyline the core computes it from a confirmed binding, so a change to anything bound (target, account, purpose, …) gives another id. Not secret |
| `PermitIssuer` | issues a `Permit` for one `TargetId`, takes back each `Receipt` once (`settle`), takes back unused permits (`withdraw`), and counts those still outstanding |
| `Permit` | leave to send one value to one target. Not `Clone`; private fields, so only an issuer makes one |
| `Delivery` | `Delivery::seal(permit, value)` consumes both: one permit carries one value. `Delivery::seal_copy(permit, &value)` consumes the permit and puts a copy of the value under it, for one approved use that needs the value more than once, such as each reconnection of an RDP session with a typed password; the copy exists only inside the delivery, and the caller keeps and clears the original. `deliver(sink)` or `cancel()` consumes the delivery. Its `Debug` shows the permit and target, and `<sealed>` for the value |
| `TargetSink` | where a value goes: names its `target()` and `accept`s the bytes. Only adapters that connect to a target implement it, such as the pipe that a program reads its password from. It must keep nothing |
| `Receipt`, `Outcome`, `Settled` | what happened, without the value: `Delivered`, `WrongTarget { sink }`, `Failed(kind)` or `NotSent` |

## Rules

- **Once:** a permit is consumed by `seal` or `seal_copy`, a delivery by
  `deliver` or `cancel`, and a receipt by `settle`. Using any of them twice
  does not compile. A value sent again needs a new permit for each copy.
- **Only to its target:** `deliver` compares the sink's `target()` with the
  permit's, byte for byte. A sink for another target never sees the value. The
  value is cleared and the receipt says `WrongTarget`, so it cannot then be
  sent elsewhere.
- **No value in errors:** a sink's error is reduced to its `io::ErrorKind`,
  because its message could have been written from the value. Errors that
  `read_exact_from` makes have fixed messages.
- **Panics:** if a sink or reader panics, the value is cleared while the
  panic unwinds. No receipt is made, so the permit stays outstanding, and its
  caller treats the attempt as unknown.
- **Serialization:** this crate does not depend on `serde`, and the orphan
  rule lets only this crate or `serde` implement `Serialize` for `Sealed`, so
  no other crate can. A crate can implement its own trait for it, such as a
  UniFFI trait, but without the bytes it has nothing to pass.

**What the types cannot do.** They stop mistakes, not a hostile crate: any
code that depends on this crate can issue a permit, compute any `TargetId`
and write a sink that claims it. That is why code serving Claude must not
depend on it. **Clearing memory is best effort:** on drop the bytes, then
the whole allocation, are overwritten with zeros by `zeroize`, whose writes
the compiler may not remove. Copies made before a value was built (a buffer
that grew, a string in Swift or GTK, a pipe buffer of the system) and copies
that the receiving program makes are outside this crate. Memory is not
locked (`mlock` needs `unsafe` code, which the workspace forbids), so a value
can reach swap. Same-user malware is out of scope
([threat model](../../../docs/threat-model.md)).

## Tests

`cargo test -p leyline-sealed` runs:

- **Checks when the tests compile** (`static_assertions`): `Sealed` has none
  of the traits listed above. `Permit`, `Delivery` and `Receipt` are not
  `Clone`, `Copy`, `Default` or `PartialEq`. `Sealed`, `Delivery` and `Permit`
  are `Send` and `Sync`.
- **Examples that must not compile** (in the documentation): printing,
  cloning and comparing a `Sealed`, borrowing its bytes, sealing two values
  with one permit, cloning a permit or receipt, making a permit without an
  issuer, and delivering twice. Stable rustdoc does not check which error a
  `compile_fail` example gives, so the checks above are the ones that name the
  trait.
- **Unit tests** (`src/tests.rs`): a value reaches a sink for its target
  once, with its exact bytes, and is cleared. A copy goes once to its
  target under a permit of its own, is cleared, and leaves the original
  whole. A sink for another target, also
  one that differs in a single byte of the digest, never sees it. A sink that
  fails, with the value in its error message, leaves only the error's kind.
  A sink that panics carries no part of the value, and the permit stays
  outstanding. A cancelled or dropped delivery is cleared. `Debug` of a
  delivery shows no value. A receipt is settled only by its issuer, and
  another issuer gives it back unchanged. Permits are never issued twice.
  withdrawing or settling another issuer's permit with the same serial number
  changes nothing. Reads of an exact length, short reads, reader errors and a
  reader that panics, each clearing the partial value and keeping it out of
  errors and panics. The length limit. Control characters. And `from_string`
  keeps the allocation it was given.

Clearing is observed through a hook inside `Drop`, after the bytes in use are
overwritten and before the allocation is released. A test cannot read memory
after it is freed without `unsafe` code. The final step is `zeroize`'s own.
Removing the overwrite in `Drop` makes the clearing tests fail, and so does
removing the target check in `deliver`.
