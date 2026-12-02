//! The `bw` session key, held by the helper while the vault is unlocked.

use std::ffi::OsString;
use std::fmt;
use std::io;
use std::os::unix::ffi::OsStringExt;

use leyline_sealed::{TargetId, TargetSink};
use zeroize::Zeroizing;

/// The session key of an unlocked `bw`. It arrives as a delivery for the
/// helper's own session target, like any value, is kept in memory that is
/// cleared on drop, and goes only into the `BW_SESSION` variable of a `bw`
/// that the helper starts (ADR 0004). `Command::env` copies it into memory
/// that std does not clear, and the kernel copies it into the child: best
/// effort.
pub struct SessionKey {
    target: TargetId,
    key: Option<Zeroizing<Vec<u8>>>,
}

impl SessionKey {
    /// An empty key for the session target `target`.
    #[must_use]
    pub fn new(target: TargetId) -> SessionKey {
        SessionKey { target, key: None }
    }

    /// Whether a key was delivered.
    #[must_use]
    pub fn is_set(&self) -> bool {
        self.key.is_some()
    }

    /// Forgets the key.
    pub fn clear(&mut self) {
        self.key = None;
    }

    /// The value of `BW_SESSION`, for one start of `bw`.
    pub(crate) fn env_value(&self) -> Option<OsString> {
        self.key.as_ref().map(|k| OsString::from_vec(k.to_vec()))
    }
}

impl fmt::Debug for SessionKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SessionKey")
            .field("set", &self.is_set())
            .finish_non_exhaustive()
    }
}

impl TargetSink for SessionKey {
    fn target(&self) -> TargetId {
        self.target
    }

    fn accept(&mut self, value: &[u8]) -> io::Result<()> {
        // A session key is printable ASCII; anything else is refused, so a
        // stray line or control character never reaches an environment.
        if value.is_empty() || !value.iter().all(u8::is_ascii_graphic) {
            return Err(io::Error::from(io::ErrorKind::InvalidData));
        }
        self.key = Some(Zeroizing::new(value.to_vec()));
        Ok(())
    }
}
