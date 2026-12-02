//! KDBX entry UUIDs as shared data writes them.

use std::fmt;

/// An entry UUID in the form shared data uses: 8-4-4-4-12 lower-case hex
/// digits. `KeePassXC` shows 32 digits without hyphens; the picker stores this
/// form. A KDBX UUID need not be version 4, so no version is checked.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct KdbxUuid(uuid::Uuid);

/// The text is not a UUID in the form shared data uses.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct NotAKdbxUuid;

impl fmt::Display for NotAKdbxUuid {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("an entry UUID is 8-4-4-4-12 lower-case hex digits")
    }
}

impl std::error::Error for NotAKdbxUuid {}

impl KdbxUuid {
    /// Parses exactly the 8-4-4-4-12 lower-case form.
    ///
    /// # Errors
    ///
    /// Any other text, including upper case, braces or no hyphens.
    pub fn parse(text: &str) -> Result<KdbxUuid, NotAKdbxUuid> {
        let shape = text.len() == 36
            && text.char_indices().all(|(i, c)| match i {
                8 | 13 | 18 | 23 => c == '-',
                _ => c.is_ascii_digit() || ('a'..='f').contains(&c),
            });
        if !shape {
            return Err(NotAKdbxUuid);
        }
        uuid::Uuid::parse_str(text)
            .map(KdbxUuid)
            .map_err(|_| NotAKdbxUuid)
    }

    /// The UUID.
    #[must_use]
    pub fn uuid(&self) -> uuid::Uuid {
        self.0
    }

    pub(crate) fn from_uuid(uuid: uuid::Uuid) -> KdbxUuid {
        KdbxUuid(uuid)
    }
}

impl fmt::Display for KdbxUuid {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        fmt::Display::fmt(&self.0.hyphenated(), f)
    }
}

impl fmt::Debug for KdbxUuid {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "KdbxUuid({self})")
    }
}
