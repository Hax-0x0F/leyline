//! A secret value in memory.

use std::io::{self, Read};

use zeroize::Zeroize;

/// One secret value: a password, a token, a passphrase or a session key.
///
/// It has no `Debug`, `Display`, `Clone`, `Copy`, `PartialEq`, `Hash`,
/// `Default`, `Deref`, `AsRef`, `Borrow` or `Into<Vec<u8>>`, and **no method
/// returns its bytes**. It reaches a program only through a [`Delivery`] to a
/// sink for its approved target. A type that holds one writes its own `Debug`
/// and shows `<sealed>` in its place.
///
/// This crate does not depend on `serde`, and Rust's orphan rule lets only
/// this crate or `serde` implement `Serialize` for it, so no other crate can
/// make it serializable. A crate could implement its own trait for it, but
/// without access to the bytes such an implementation has nothing to give.
///
/// **Clearing memory is best effort.** When the value is dropped, also during
/// a panic, its bytes and then its whole allocation are overwritten with
/// zeros (`zeroize`, whose writes the compiler may not remove). Copies made
/// before it was built (a buffer that grew, a string in Swift or GTK, a pipe
/// buffer of the system) and copies that the receiving program makes are
/// outside its control. Memory is not locked, so a value can reach swap.
/// Same-user malware is out of scope (threat model).
///
/// It cannot be printed for a person or for debugging:
///
/// ```compile_fail
/// let value = leyline_sealed::Sealed::from_string(String::from("synthetic"));
/// println!("{value}");
/// ```
///
/// ```compile_fail
/// let value = leyline_sealed::Sealed::from_string(String::from("synthetic"));
/// println!("{value:?}");
/// ```
///
/// It cannot be copied or compared:
///
/// ```compile_fail
/// let value = leyline_sealed::Sealed::from_string(String::from("synthetic"));
/// let copy = value.clone();
/// ```
///
/// ```compile_fail
/// let a = leyline_sealed::Sealed::from_string(String::from("synthetic"));
/// let b = leyline_sealed::Sealed::from_string(String::from("synthetic"));
/// let _ = a == b;
/// ```
///
/// Its bytes cannot be borrowed:
///
/// ```compile_fail
/// fn bytes<T: AsRef<[u8]>>(_: &T) {}
/// bytes(&leyline_sealed::Sealed::from_string(String::from("synthetic")));
/// ```
///
/// ```compile_fail
/// let value = leyline_sealed::Sealed::from_string(String::from("synthetic"));
/// let bytes: &[u8] = &*value;
/// ```
///
/// [`Delivery`]: crate::Delivery
#[must_use = "a secret value that is not delivered is only cleared"]
pub struct Sealed {
    bytes: Vec<u8>,
}

impl Sealed {
    /// The longest value that [`Sealed::read_exact_from`] accepts, in bytes.
    /// Passwords, tokens and session keys are far shorter.
    pub const MAX_LEN: usize = 64 * 1024;

    /// Takes the bytes of `bytes` without copying them. Copies made before,
    /// for example when the vector grew, are not cleared.
    pub fn from_vec(bytes: Vec<u8>) -> Sealed {
        Sealed { bytes }
    }

    /// Takes the bytes of `text` without copying them. Copies made before,
    /// for example when the string grew, are not cleared.
    pub fn from_string(text: String) -> Sealed {
        Sealed::from_vec(text.into_bytes())
    }

    /// Reads exactly `len` bytes from `reader` into a buffer of exactly that
    /// size, so it never grows and leaves no copy behind.
    ///
    /// # Errors
    ///
    /// `InvalidInput` if `len` is over [`Sealed::MAX_LEN`], before anything
    /// is allocated or read; `UnexpectedEof`, with a fixed message, if the
    /// reader ends first; or the reader's own error. The bytes read so far
    /// are cleared, also if the reader panics, and no error made here
    /// contains any of them.
    pub fn read_exact_from<R: Read + ?Sized>(reader: &mut R, len: usize) -> io::Result<Sealed> {
        if len > Sealed::MAX_LEN {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "a secret value is longer than the limit",
            ));
        }
        // Owned by a `Sealed` before the first byte arrives, so an error or
        // a panic in the reader clears what was read. The zeros only size
        // the buffer, and `read_exact` overwrites them; on an error the value
        // is dropped and never used, so they never act as a password.
        let mut value = Sealed::from_vec(vec![0; len]);
        match reader.read_exact(&mut value.bytes) {
            Ok(()) => Ok(value),
            Err(error) if error.kind() == io::ErrorKind::UnexpectedEof => Err(io::Error::new(
                io::ErrorKind::UnexpectedEof,
                "a secret value ended early",
            )),
            Err(error) => Err(error),
        }
    }

    /// The length in bytes. It says something about the value, so it is for
    /// checks inside Leyline and never shown or passed to a shell.
    #[must_use]
    pub fn len(&self) -> usize {
        self.bytes.len()
    }

    /// Whether the value is empty.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.bytes.is_empty()
    }

    /// Whether the value could act as more than text where it is typed: a
    /// control character (U+0000 to U+001F, U+007F to U+009F), a line or
    /// paragraph separator (U+2028, U+2029), or a character that changes the
    /// direction of text (U+061C, U+200E, U+200F, U+202A to U+202E, U+2066 to
    /// U+2069). A value that is not UTF-8 counts too, because a terminal or
    /// program could read its bytes in another way. ADR 0004 refuses such a
    /// password for the `sudo` shortcut, because a line break could act like
    /// Enter.
    #[must_use]
    pub fn has_control_characters(&self) -> bool {
        // `from_utf8` borrows the bytes; it never copies them.
        match std::str::from_utf8(&self.bytes) {
            Ok(text) => text.chars().any(acts_as_control),
            Err(_) => true,
        }
    }

    /// The bytes, for a delivery that has checked its target. Never public.
    pub(crate) fn bytes(&self) -> &[u8] {
        &self.bytes
    }
}

impl Drop for Sealed {
    fn drop(&mut self) {
        // Overwrite the bytes in use, then (through `Vec`'s `Zeroize`) the
        // whole allocation, including spare capacity, and clear the length.
        self.bytes.as_mut_slice().zeroize();
        #[cfg(test)]
        crate::tests::observe_drop(&self.bytes);
        self.bytes.zeroize();
    }
}

/// Characters that act as more than text, as [`Sealed::has_control_characters`]
/// lists them.
fn acts_as_control(c: char) -> bool {
    c.is_control()
        || matches!(
            c,
            '\u{2028}'
                | '\u{2029}'
                | '\u{061C}'
                | '\u{200E}'
                | '\u{200F}'
                | '\u{202A}'..='\u{202E}'
                | '\u{2066}'..='\u{2069}'
        )
}
