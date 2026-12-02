//! Frames and messages between Leyline and its vault helpers (ADR 0004).
//!
//! A frame is one byte of kind, four bytes of length (big-endian), then
//! the bytes. A **metadata** frame holds one JSON message, at most
//! [`MAX_META`] bytes. A **value** frame holds raw bytes, at most
//! [`leyline_sealed::Sealed::MAX_LEN`], and is read straight into
//! [`leyline_sealed::Sealed`]; it may only follow a message that announces
//! it. Every response echoes its request's id and reference (S7).
//!
//! This crate depends on `leyline-sealed`, never on `leyline-core`: a
//! helper gets [`VaultRef`]s, not a workspace.

use std::fmt;
use std::io::{self, Read, Write};

use leyline_sealed::{Sealed, TargetId, TargetSink};
use serde::{Deserialize, Serialize};

/// The largest metadata frame.
pub const MAX_META: usize = 1024 * 1024;

/// The kind byte of a metadata frame.
pub const KIND_META: u8 = 1;

/// The kind byte of a value frame.
pub const KIND_VALUE: u8 = 2;

/// One item in a vault, as a helper understands it: no workspace, no
/// alias, only what the helper reads.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "vault", rename_all = "lowercase", deny_unknown_fields)]
pub enum VaultRef {
    /// A KDBX entry by UUID (8-4-4-4-12, lower case), and a field.
    Kdbx {
        /// The entry UUID.
        entry: String,
        /// The field.
        field: String,
    },
    /// A Vaultwarden item by id, and a field.
    Vaultwarden {
        /// The item id.
        item: String,
        /// The field.
        field: String,
    },
}

/// What a request asks.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "kebab-case", deny_unknown_fields)]
pub enum Op {
    /// The state of an item, without its value.
    State {
        /// The item.
        reference: VaultRef,
    },
    /// One value; the response announces a value frame.
    Read {
        /// The item.
        reference: VaultRef,
    },
    /// Items whose metadata contains the query. The query never reaches a
    /// program's arguments.
    Search {
        /// The text.
        query: String,
        /// At most this many.
        limit: usize,
    },
    /// Opens a KDBX database for this one request: sent first to a KDBX
    /// helper, followed by a value frame with the password.
    KdbxOpen {
        /// The database file.
        path: String,
        /// The key file, if any.
        key_file: Option<String>,
    },
    /// Sets up the `bw` of this helper: sent first to a Vaultwarden helper.
    BwStart {
        /// The `bw` program.
        program: String,
        /// The helper's own folder for this vault.
        root: String,
        /// A CA file for a self-signed server.
        ca_file: Option<String>,
    },
    /// `bw config server`.
    BwServer {
        /// The server URL.
        url: String,
    },
    /// `bw login`, followed by a value frame with the master password.
    BwLogin {
        /// The account's e-mail address.
        email: String,
    },
    /// `bw unlock`, followed by a value frame with the master password.
    BwUnlock,
    /// `bw lock`; the helper forgets the session key.
    BwLock,
    /// `bw sync`.
    BwSync,
    /// `bw status`.
    BwStatus,
    /// `bw --version`, for the settings.
    BwVersion,
    /// The helper's own hardening, for tests and diagnostics.
    Hardening,
}

impl Op {
    /// Whether a value frame follows this request.
    #[must_use]
    pub fn sends_value(&self) -> bool {
        matches!(
            self,
            Op::KdbxOpen { .. } | Op::BwLogin { .. } | Op::BwUnlock
        )
    }

    /// The reference a response must echo.
    #[must_use]
    pub fn reference(&self) -> Option<&VaultRef> {
        match self {
            Op::State { reference } | Op::Read { reference } => Some(reference),
            _ => None,
        }
    }
}

/// One request.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    /// Chosen by the caller, echoed by the response.
    pub id: u64,
    /// What is asked.
    pub op: Op,
}

/// The state of an item.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "kebab-case", deny_unknown_fields)]
pub enum ItemState {
    /// It can be read; its user name, if any. Untrusted text.
    Ok {
        /// The user name.
        user: Option<String>,
    },
    /// No item has the id.
    Missing,
    /// In the recycle bin or trash.
    Deleted,
    /// More than one item has the id.
    Ambiguous,
    /// No such field.
    FieldMissing,
    /// The field is never read as a secret.
    FieldRefused,
}

/// One item for the picker: metadata only.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Summary {
    /// The entry UUID or item id.
    pub id: String,
    /// The title or name.
    pub title: String,
    /// The user name.
    pub user: Option<String>,
    /// URLs.
    pub urls: Vec<String>,
    /// Whether it is deleted.
    pub deleted: bool,
    /// Fields that can be read as secrets.
    pub secret_fields: Vec<String>,
}

/// What happened.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "outcome", rename_all = "kebab-case", deny_unknown_fields)]
pub enum Outcome {
    /// Done.
    Done,
    /// An item's state.
    State {
        /// The state.
        state: ItemState,
    },
    /// Search results.
    Items {
        /// The items.
        items: Vec<Summary>,
    },
    /// A value frame follows.
    Value,
    /// `bw status`.
    Status {
        /// `unauthenticated`, `locked` or `unlocked`.
        status: String,
    },
    /// `bw --version`.
    Version {
        /// The version, at most 64 printable characters.
        version: String,
    },
    /// The helper's hardening.
    Hardening {
        /// The soft core-file limit.
        core_limit: u64,
        /// Whether the process can be dumped (Linux), if known.
        dumpable: Option<bool>,
    },
    /// An error, as a fixed code (the name of a `leyline_vault::VaultError`
    /// variant, or `protocol`).
    Error {
        /// The code.
        code: String,
    },
}

/// One response.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Response {
    /// The request's id.
    pub id: u64,
    /// The request's reference, if it had one.
    pub reference: Option<VaultRef>,
    /// What happened.
    pub outcome: Outcome,
}

/// Why a frame or message was refused. Never holds the bytes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ProtocolError {
    /// The stream ended, also in the middle of a frame.
    Closed,
    /// Reading or writing failed.
    Io(io::ErrorKind),
    /// A frame of an unknown kind.
    BadKind,
    /// A frame over its limit.
    TooLarge,
    /// A value frame where a message was expected, or the other way round.
    Unexpected,
    /// A message that is not valid JSON of the expected shape.
    BadMessage,
    /// A response to another request: another id or reference.
    Mismatch,
}

impl fmt::Display for ProtocolError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            ProtocolError::Closed => "the helper closed the channel",
            ProtocolError::Io(_) => "the channel failed",
            ProtocolError::BadKind => "a frame of an unknown kind",
            ProtocolError::TooLarge => "a frame over its limit",
            ProtocolError::Unexpected => "a frame that was not expected",
            ProtocolError::BadMessage => "a message that was not understood",
            ProtocolError::Mismatch => "a response to another request",
        })
    }
}

impl std::error::Error for ProtocolError {}

fn io_error(e: &io::Error) -> ProtocolError {
    if e.kind() == io::ErrorKind::UnexpectedEof {
        ProtocolError::Closed
    } else {
        ProtocolError::Io(e.kind())
    }
}

/// One frame read: a message's bytes, or a sealed value.
pub enum Frame {
    /// A metadata frame.
    Meta(Vec<u8>),
    /// A value frame, read straight into `Sealed`.
    Value(Sealed),
}

impl fmt::Debug for Frame {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Frame::Meta(bytes) => write!(f, "Meta({} bytes)", bytes.len()),
            Frame::Value(_) => f.write_str("Value(<sealed>)"),
        }
    }
}

/// Reads one frame.
///
/// # Errors
///
/// See [`ProtocolError`].
pub fn read_frame(reader: &mut dyn Read) -> Result<Frame, ProtocolError> {
    let mut head = [0u8; 5];
    reader.read_exact(&mut head).map_err(|e| io_error(&e))?;
    let len = usize::try_from(u32::from_be_bytes([head[1], head[2], head[3], head[4]]))
        .map_err(|_| ProtocolError::TooLarge)?;
    match head[0] {
        KIND_META => {
            if len > MAX_META {
                return Err(ProtocolError::TooLarge);
            }
            let mut bytes = vec![0u8; len];
            reader.read_exact(&mut bytes).map_err(|e| io_error(&e))?;
            Ok(Frame::Meta(bytes))
        }
        KIND_VALUE => {
            if len > Sealed::MAX_LEN {
                return Err(ProtocolError::TooLarge);
            }
            Sealed::read_exact_from(reader, len)
                .map(Frame::Value)
                .map_err(|e| io_error(&e))
        }
        _ => Err(ProtocolError::BadKind),
    }
}

/// Reads one message of type `T`.
///
/// # Errors
///
/// [`ProtocolError::Unexpected`] for a value frame, and the rest of
/// [`ProtocolError`].
pub fn read_message<T: for<'de> Deserialize<'de>>(
    reader: &mut dyn Read,
) -> Result<T, ProtocolError> {
    match read_frame(reader)? {
        Frame::Meta(bytes) => decode(&bytes),
        Frame::Value(_) => Err(ProtocolError::Unexpected),
    }
}

/// Decodes one message. `serde_json`'s error, which can quote the input, is
/// dropped.
///
/// # Errors
///
/// [`ProtocolError::BadMessage`].
pub fn decode<T: for<'de> Deserialize<'de>>(bytes: &[u8]) -> Result<T, ProtocolError> {
    serde_json::from_slice(bytes).map_err(|_| ProtocolError::BadMessage)
}

/// Writes one message.
///
/// # Errors
///
/// See [`ProtocolError`].
pub fn write_message<T: Serialize>(
    writer: &mut dyn Write,
    message: &T,
) -> Result<(), ProtocolError> {
    let bytes = serde_json::to_vec(message).map_err(|_| ProtocolError::BadMessage)?;
    write_frame(writer, KIND_META, &bytes)
}

fn write_frame(writer: &mut dyn Write, kind: u8, bytes: &[u8]) -> Result<(), ProtocolError> {
    let limit = if kind == KIND_META {
        MAX_META
    } else {
        Sealed::MAX_LEN
    };
    if bytes.len() > limit {
        return Err(ProtocolError::TooLarge);
    }
    let len = u32::try_from(bytes.len()).map_err(|_| ProtocolError::TooLarge)?;
    let mut head = [kind, 0, 0, 0, 0];
    head[1..].copy_from_slice(&len.to_be_bytes());
    writer.write_all(&head).map_err(|e| io_error(&e))?;
    writer.write_all(bytes).map_err(|e| io_error(&e))?;
    writer.flush().map_err(|e| io_error(&e))
}

/// A sink that writes the value it receives as one value frame: the only
/// way a value enters a channel.
pub struct ValueFrameSink<'a> {
    target: TargetId,
    writer: &'a mut dyn Write,
}

impl<'a> ValueFrameSink<'a> {
    /// A sink for `target` that writes to `writer`.
    pub fn new(target: TargetId, writer: &'a mut dyn Write) -> ValueFrameSink<'a> {
        ValueFrameSink { target, writer }
    }
}

impl TargetSink for ValueFrameSink<'_> {
    fn target(&self) -> TargetId {
        self.target
    }

    fn accept(&mut self, value: &[u8]) -> io::Result<()> {
        write_frame(self.writer, KIND_VALUE, value).map_err(|e| match e {
            ProtocolError::Io(kind) => io::Error::from(kind),
            ProtocolError::Closed => io::Error::from(io::ErrorKind::BrokenPipe),
            _ => io::Error::from(io::ErrorKind::InvalidInput),
        })
    }
}

#[cfg(test)]
mod tests;
